#!/usr/bin/env python3
"""Setup 6.1.4 backdrop regression proof.

Extracts the PRODUCTION MirsaBackdropFrameKey/env, MirsaWindowBackdropHost and
MirsaScreenAnchored from ios-app/Apps/MirsaStyle.swift, builds a pure-Swift
x86_64 simulator fixture (no arm64 deps), renders it full-window in a real
UIWindow and samples pixels. The child painted by MirsaScreenAnchored is a
solid magenta diagnostic (not the Aurora), so the test measures exactly the
bounds the anchoring code gives a backdrop. The full candidate also includes
the exact extracted production fallback base, sampled separately.

Variants (all rendered full-window with real safe-area insets):
  baseline613  SetupView structure at 613: ZStack{ Anchored } no host.
  host614      ZStack{ Anchored } wrapped in MirsaWindowBackdropHost.
  full614      exact production opaque fallback base + host + mirsaHidesScrollEdgeEffect() on a full-height
               ScrollView (the candidate). GATED.
Tests fallback+anchor together, unlike the old fixture that omitted the base.
Reports magenta, exact production-base and combined coverage separately.
Gates: full614 combined (magenta OR production base) >=99.9% of every edge band. host614 and
baseline613 are REPORTED (iOS 26 system scroll-edge fade is the suspected cause;
run on an iOS 26 simulator). --require-baseline-bad only WARNS if baseline does
not reproduce (fixture is not the full Setup). Source guards ensure SetupView applies host + base.

Usage: scripts/test-setup614-backdrop.py [--device "iPhone 15 Pro Max"]
       [--out DIR] [--require-baseline-bad] [--source-only]
Needs macOS with Xcode (x86_64 simulator). Exit 0 pass, 1 fail.
"""
import argparse, plistlib, json, os, re, subprocess, sys, shutil, tempfile, shlex, time

# Stage diagnostics must survive runner cancellation, including source guard output.
sys.stdout.reconfigure(line_buffering=True)
sys.stderr.reconfigure(line_buffering=True)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STYLE = os.path.join(ROOT, "ios-app/Apps/MirsaStyle.swift")
SETUP = os.path.join(ROOT, "ios-app/Apps/SetupView.swift")

def block(src, header_re):
    """header_re must match up to AND INCLUDING the opening brace of the block;
    optional lookahead (?=...) may follow to disambiguate."""
    m = re.search(header_re, src, re.M)
    if not m: sys.exit("FAIL cannot find production source: " + header_re)
    i = m.end() - 1
    if src[i] != "{": sys.exit("FAIL header regex must end at the opening brace: " + header_re)
    d = 0
    for j in range(i, len(src)):
        d += src[j] == "{"; d -= src[j] == "}"
        if d == 0: return src[m.start():j + 1]
    sys.exit("FAIL unbalanced braces " + header_re)

DESIGN = os.path.join(ROOT, "ios-app/Apps/MirsaDesign.swift")

def extract_helper():
    s = open(DESIGN, encoding="utf-8").read()
    out = block(s, r"^extension View \{(?=\s*\n\s*/// iOS 26 draws a \"scroll edge effect\")")
    assert "func mirsaHidesScrollEdgeEffect" in out and out.count("{") == out.count("}")
    return out

def extract():
    s = open(STYLE, encoding="utf-8").read()
    parts = [
        block(s, r"^private struct MirsaBackdropFrameKey: EnvironmentKey \{"),
        block(s, r"^extension EnvironmentValues \{(?=\s*\n\s*var mirsaBackdropFrame)"),
        block(s, r"^struct MirsaWindowBackdropHost: ViewModifier \{"),
        block(s, r"^struct MirsaScreenAnchored<Content: View>: View \{"),
    ]
    parts.append(extract_helper())
    out = "\n\n".join(parts)
    assert out.count("{") == out.count("}"), "extracted source unbalanced"
    assert out.count("extension EnvironmentValues") == 1
    assert "mirsaBackdropFrame" in out.split("extension EnvironmentValues")[1].split("struct MirsaWindowBackdropHost")[0]
    assert "scrollEdgeEffectHidden" in out
    return out

def setupview_body():
    s = open(SETUP, encoding="utf-8").read()
    m = re.search(r"var body: some View \{", s)
    end = s.index(".sheet(isPresented: $showPairing", m.end())
    return s[m.start():end]

def extract_base():
    # Only the production declaration is accepted; never synthesize a fixture colour.
    b = setupview_body()
    matches = re.findall(r"Color\(red: 9 / 255, green: 10 / 255, blue: 30 / 255\)\.ignoresSafeArea\(\)", b)
    if len(matches) != 1:
        sys.exit("FAIL expected exactly one production opaque base declaration")
    base = matches[0]
    if b.index(base) >= b.index("AuroraBackground()"):
        sys.exit("FAIL production opaque base must precede AuroraBackground")
    return base

def fixture_source():
    return SWIFT.replace("//__EXTRACTED__", extract()).replace("//__PRODUCTION_BASE__", extract_base())

def source_guards():
    b = setupview_body(); ok = True
    def chk(c, msg):
        nonlocal ok
        print(("PASS " if c else "FAIL ") + msg); ok &= bool(c)
    chk("MirsaWindowBackdropHost()" in b, "SetupView body applies MirsaWindowBackdropHost")
    ia, ib = b.find("AuroraBackground()"), b.find("ignoresSafeArea()")
    chk(0 <= ib < ia, "opaque ignoresSafeArea base precedes AuroraBackground")
    sv = b.split("AuroraBackground()")[1].split("if let busy")[0]
    chk("mirsaHidesScrollEdgeEffect()" in sv, "Setup ScrollView applies production mirsaHidesScrollEdgeEffect()")
    chk(re.search(r"ScrollView\s*\{", b) and b.find("ScrollView") > ia, "ScrollView (controls) stays above backdrop, not ignoring safe area")
    chk(not re.search(r"ScrollView[\s\S]{0,4000}?\.ignoresSafeArea", b.split("AuroraBackground()")[1].split(".mirsaStatusBarScrim")[0]), "controls not blanket-ignoring safe area")
    base = extract_base()
    fixture = fixture_source()
    candidate = block(fixture, r"struct Full614: View \{")
    chk(candidate.count(base) == 1 and candidate.index(base) < candidate.index("MirsaScreenAnchored"),
        "candidate uses exact extracted production base before anchored diagnostic")
    chk(base not in block(fixture, r"struct Baseline613: View \{") and
        base not in block(fixture, r"struct Host614: View \{"),
        "baseline613 and host614 remain without production fallback base")
    return ok

SWIFT = r'''
import SwiftUI
import UIKit

//__EXTRACTED__

let magenta = Color(red: 1, green: 0, blue: 1)
struct Diag: View { let size: CGSize; var body: some View { magenta.frame(width: size.width, height: size.height) } }
struct Controls: View {
  let hide: Bool
  var body: some View {
    ScrollView {
      VStack(spacing: 0) { Text("controls").padding(.top, 40); Color.clear.frame(height: 2400) }.padding(.horizontal, 20)
    }.scrollIndicators(.hidden).modifier(Hide(on: hide))
  }
}
struct Hide: ViewModifier { let on: Bool; @ViewBuilder func body(content: Content) -> some View { if on { content.mirsaHidesScrollEdgeEffect() } else { content } } }
struct Baseline613: View { var body: some View { ZStack { MirsaScreenAnchored { Diag(size: $0) }; Controls(hide: false) } } }
struct Host614: View { var body: some View { ZStack { MirsaScreenAnchored { Diag(size: $0) }; Controls(hide: false) }.modifier(MirsaWindowBackdropHost()) } }
struct Full614: View { var body: some View { ZStack { //__PRODUCTION_BASE__
 MirsaScreenAnchored { Diag(size: $0) }; Controls(hide: true) }.modifier(MirsaWindowBackdropHost()) } }

func sample(_ img: UIImage) -> [String: Any] {
  guard let cg = img.cgImage else { return ["error": "noimage"] }
  let w = cg.width, h = cg.height
  var px = [UInt8](repeating: 0, count: w * h * 4)
  let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
  func isMag(_ x: Int, _ y: Int) -> Bool { let i = (y * w + x) * 4; return px[i] > 235 && px[i+1] < 20 && px[i+2] > 235 }
  // Match only the exact production RGB within two 8-bit levels per channel.
  // Opaque base and magenta classes are disjoint; no coordinate/nonwhite heuristic.
  func isBase(_ x: Int, _ y: Int) -> Bool {
    let i = (y * w + x) * 4
    return abs(Int(px[i]) - 9) <= 2 && abs(Int(px[i+1]) - 10) <= 2 &&
      abs(Int(px[i+2]) - 30) <= 2 && px[i+3] == 255
  }
  let s = img.scale
  let top = Int(CGFloat(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0) * s)
  let bot = Int(CGFloat(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.bottom ?? 0) * s)
  func frac(_ xs: Range<Int>, _ ys: Range<Int>, _ predicate: (Int, Int) -> Bool) -> Double {
    var n = 0, t = 0
    for y in ys { for x in xs { t += 1; if predicate(x,y) { n += 1 } } }
    return t == 0 ? -1 : Double(n) / Double(t)
  }
  func coverage(_ predicate: (Int, Int) -> Bool) -> [String: Double] {
    return ["top": frac(0..<w, 0..<max(top,1), predicate),
      "bottom": frac(0..<w, (h-max(bot,1))..<h, predicate),
      "left": frac(0..<4, 0..<h, predicate), "right": frac((w-4)..<w, 0..<h, predicate),
      "middle": frac(0..<w, (h/2)..<(h/2+50), predicate)]
  }
  let magentaCoverage = coverage(isMag)
  return ["w": w, "h": h, "safeTopPx": top, "safeBottomPx": bot,
    "magenta": magentaCoverage, "productionBase": coverage(isBase),
    "combinedBackdrop": coverage { isMag($0,$1) || isBase($0,$1) }]

}

class AD: UIResponder, UIApplicationDelegate {
  var window: UIWindow?
  func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    let win = UIWindow(frame: UIScreen.main.bounds); window = win; win.makeKeyAndVisible()
    let variants: [(String, AnyView)] = [("baseline613", AnyView(Baseline613())), ("host614", AnyView(Host614())), ("full614", AnyView(Full614()))]
    var i = 0
    func next() {
      if i >= variants.count { fflush(stdout); exit(0) }
      let (name, v) = variants[i]; i += 1
      win.rootViewController = UIHostingController(rootView: v)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        let img = UIGraphicsImageRenderer(bounds: win.bounds).image { _ in win.drawHierarchy(in: win.bounds, afterScreenUpdates: true) }
        var r = sample(img); r["safeTop"] = win.safeAreaInsets.top; r["safeBottom"] = win.safeAreaInsets.bottom
        if let d = img.pngData() { try? d.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + name + ".png")) }
        let j = try! JSONSerialization.data(withJSONObject: r, options: [.sortedKeys])
        print("RESULT " + name + " " + String(data: j, encoding: .utf8)!); fflush(stdout)
        next()
      }
    }
    next(); return true
  }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AD.self))
'''

def run(cmd, **k):
    timeout = k.pop("timeout", 180)
    stage = shlex.join(cmd)
    print("RUN timeout=%ss %s" % (timeout, stage), flush=True)
    started = time.monotonic()
    try:
        result = subprocess.run(cmd, text=True, capture_output=True, timeout=timeout, **k)
    except subprocess.TimeoutExpired as exc:
        print("FAIL stage timeout after %.2fs: %s" % (time.monotonic() - started, stage), flush=True)
        for label, value in (("stdout", exc.stdout), ("stderr", exc.stderr)):
            if isinstance(value, bytes):
                value = value.decode("utf-8", errors="replace")
            print(label + ":\n" + (value or ""), flush=True)
        sys.exit(1)
    print("DONE elapsed=%.2fs returncode=%d %s" % (time.monotonic() - started, result.returncode, stage), flush=True)
    if result.returncode:
        print("stdout:\n" + result.stdout, flush=True)
        print("stderr:\n" + result.stderr, flush=True)
    return result

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--device", default="iPhone 15 Pro Max")
    ap.add_argument("--out", default=os.path.join(ROOT, "build/setup614-backdrop"))
    ap.add_argument("--require-baseline-bad", action="store_true")
    ap.add_argument("--source-only", action="store_true")
    a = ap.parse_args()
    ok = source_guards()
    if a.source_only: sys.exit(0 if ok else 1)
    os.makedirs(a.out, exist_ok=True)
    src = os.path.join(a.out, "main.swift")
    full = fixture_source()
    code = re.sub(r'"(?:\\.|[^"\\])*"', '""', full)  # drop string literals
    if code.count("{") != code.count("}") or code.count("(") != code.count(")"):
        sys.exit("FAIL generated fixture has unbalanced braces/parens")
    open(src, "w").write(full)
    app = os.path.join(a.out, "Fixture.app"); shutil.rmtree(app, ignore_errors=True); os.makedirs(app)
    sdk = run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"]).stdout.strip()
    c = run(["xcrun", "swiftc", "-sdk", sdk, "-target", "x86_64-apple-ios18.0-simulator", "-parse-as-library" if False else "-Onone", src, "-o", app + "/Fixture"])
    if c.returncode: print(c.stderr); sys.exit("FAIL fixture compile")
    with open(app + "/Info.plist", "wb") as f:
        plistlib.dump({"CFBundleIdentifier": "test.setup614.backdrop", "CFBundleExecutable": "Fixture",
            "CFBundleName": "Fixture", "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1", "MinimumOSVersion": "18.0", "UIDeviceFamily": [1],
            "UILaunchScreen": {}, "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
            "DTPlatformName": "iphonesimulator", "UIApplicationSupportsIndirectInputEvents": True}, f)
    cs = run(["codesign", "--force", "-s", "-", app])
    if cs.returncode: sys.exit("FAIL codesign fixture: " + cs.stderr)
    lst = json.loads(run(["xcrun", "simctl", "list", "-j", "devices", "available"]).stdout)
    cands = []
    for rt, ds in lst["devices"].items():
        m = re.search(r"iOS-(\d+)-(\d+)", rt)
        if not m or int(m.group(1)) < 26: continue
        for d in ds:
            if "iPhone" in d["name"]: cands.append((int(m.group(1)), int(m.group(2)), d))
    cands.sort(key=lambda c: (c[0], c[1]), reverse=True)
    pick = next((c for c in cands if c[2]["name"] == a.device), None)         or next((c for c in cands if "Pro Max" in c[2]["name"]), None)         or (cands[0] if cands else None)
    if not pick: sys.exit("FAIL no available iOS 26 or newer iPhone simulator")
    udid = pick[2]["udid"]
    print("INFO simulator %s iOS %d.%d %s%s" % (pick[2]["name"], pick[0], pick[1], udid, "" if pick[2]["name"] == a.device else " (requested %s missing, fallback)" % a.device))
    run(["xcrun", "simctl", "boot", udid]); run(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=420)
    ins = run(["xcrun", "simctl", "install", udid, app], timeout=420)
    if ins.returncode: sys.exit("FAIL simctl install: " + ins.stderr)
    l = run(["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", udid, "test.setup614.backdrop"], timeout=120)
    res = {}
    for line in (l.stdout + l.stderr).splitlines():
        m = re.search(r"RESULT (\w+) (\{.*\})", line)
        if m: res[m.group(1)] = json.loads(m.group(2))
    dc = run(["xcrun", "simctl", "get_app_container", udid, "test.setup614.backdrop", "data"])
    if dc.returncode: sys.exit("FAIL get_app_container: " + dc.stderr)
    tmpd = os.path.join(dc.stdout.strip(), "tmp")
    for n in ("baseline613", "host614", "full614"):
        f = os.path.join(tmpd, n + ".png")
        if not os.path.exists(f): sys.exit("FAIL missing screenshot " + f)
        shutil.copy(f, os.path.join(a.out, n + ".png"))
    json.dump(res, open(os.path.join(a.out, "results.json"), "w"), indent=1)
    print(json.dumps(res, indent=1))
    if set(res) != {"baseline613", "host614", "full614"}: sys.exit("FAIL fixture produced no results")
    edges = ("top", "bottom", "left", "right")
    ok_ = lambda r: all(r[e] >= 0.999 for e in edges)
    h = res["full614"]
    if h["safeTop"] <= 0 or h["safeBottom"] <= 0: sys.exit("FAIL invalid test: simulator reported zero safe-area insets")
    ok &= ok_(h["combinedBackdrop"])
    print(("PASS" if ok_(h["combinedBackdrop"]) else "FAIL") + " full614 production fallback OR magenta covers all edges incl safe areas")
    for n in ("baseline613", "host614"):
        r = res[n]["magenta"]
        print("INFO %s %s %s" % (n, "COVERS edges" if ok_(r) else "LEAVES GAPS", json.dumps({e: round(r[e], 4) for e in edges})))
    bad = not ok_(res["baseline613"]["magenta"])
    if a.require_baseline_bad and not bad: print("WARN baseline613 did not reproduce in fixture (not the full Setup); not failing")
    sys.exit(0 if ok else 1)

main()
