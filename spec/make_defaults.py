# Generates profiles.default.json (the factory profile set) and the minified
# firmware/profiles.json. Paths are relative to this file, so it runs from any directory:
#   python3 spec/make_defaults.py
import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
def K(*k): return {"type":"keys","keys":list(k)}
def M(c): return {"type":"media","code":c}
def H(a,arg=None):
    d={"type":"host","action":a}
    if arg is not None: d["arg"]=arg
    return d
NONE={"type":"none"}
def key(label,tap,toast="",hold=None,confirm=False,bind=None):
    return {"label":label,"toast":toast,"tap":tap,"hold":hold,"confirm":confirm,"bind":bind}
def hold(name,l,r): return {"name":name,"left":l,"right":r}
def knob(label,l,r,press,fl=None,fr=None):
    return {"label":label,"turn":{"left":l,"right":r,"fastLeft":fl,"fastRight":fr},"press":press}
def prof(id,name,apps,color,knob,keys,onEnter=None):
    assert len(keys)==6
    return {"id":id,"name":name,"apps":apps,"color":color,"onEnter":onEnter,"knob":knob,"keys":keys}

PLAY=K("SPACE")
JOG=lambda: knob("JOG",K("LEFT_ARROW"),K("RIGHT_ARROW"),PLAY,K("SHIFT","LEFT_ARROW"),K("SHIFT","RIGHT_ARROW"))
EDITS=hold("EDITS",K("UP_ARROW"),K("DOWN_ARROW"))
MARKERS=hold("MARKERS",K("SHIFT","UP_ARROW"),K("SHIFT","DOWN_ARROW"))
NUDGE=hold("NUDGE",K("COMMA"),K("PERIOD"))
ZOOM=hold("ZOOM",K("CMD","MINUS"),K("CMD","EQUALS"))
HISTORY=hold("HISTORY",K("CMD","Z"),K("CMD","SHIFT","Z"))
SHUTTLE=hold("SHUTTLE",{"type":"shuttle","step":-1},{"type":"shuttle","step":1})
RESOLVE=["com.blackmagic-design.DaVinciResolve"]
BROWSERS=["company.thebrowser.dia","company.thebrowser.Browser","com.google.Chrome","com.apple.Safari","org.mozilla.firefox","com.brave.Browser","com.microsoft.edgemac"]
TABS=hold("TABS",K("CTRL","SHIFT","TAB"),K("CTRL","TAB"))

profiles=[
 prof("resolve-edit","EDIT",RESOLVE,"#0028FF",JOG(),[
   key("<TRIM",K("CMD","SHIFT","LEFT_BRACKET"),"RIPPLE HD",EDITS),
   key("CUT",K("CMD","B"),"BLADE",NUDGE),
   key("TRIM>",K("CMD","SHIFT","RIGHT_BRACKET"),"RIPPLE TL",MARKERS),
   key("MARK",K("M"),"MARKER",ZOOM),
   key("UNDO",K("CMD","Z"),"UNDO",HISTORY),
   key("R.DEL",K("DELETE"),"RIPPLE DEL",SHUTTLE)],
   onEnter=K("SHIFT","FOUR")),
 prof("resolve-fine","FINE",RESOLVE,"#00B4FF",JOG(),[
   key("IN",K("I"),"MARK IN",EDITS),
   key("OUT",K("O"),"MARK OUT",MARKERS),
   key("CLR IO",K("OPT","X"),"CLEAR I/O"),
   key("SELECT",K("SHIFT","V"),"SEL CLIP",NUDGE),
   key("LIFT",K("BACKSPACE"),"LIFT",ZOOM),
   key("R.DEL",K("DELETE"),"RIPPLE DEL",SHUTTLE)],
   onEnter=K("SHIFT","FOUR")),
 prof("resolve-color","COLOR",RESOLVE,"#FF0078",
   knob("CLIPS",K("UP_ARROW"),K("DOWN_ARROW"),PLAY),[
   key("+NODE",K("OPT","S"),"SERIAL ND",hold("FRAMES",K("LEFT_ARROW"),K("RIGHT_ARROW"))),
   key("NODE",K("CMD","D"),"NODE ON/OF"),
   key("BYPASS",K("SHIFT","D"),"BYPASS ALL"),
   key("STILL",K("OPT","CMD","G"),"GRAB STILL"),
   key("WIPE",K("CMD","W"),"WIPE"),
   key("=PREV",K("EQUALS"),"COPY PREV",HISTORY)],
   onEnter=K("SHIFT","SIX")),
 prof("imovie","IMOVIE",["com.apple.iMovieApp"],"#A000FF",
   knob("JOG",K("LEFT_ARROW"),K("RIGHT_ARROW"),PLAY),[
   key("SPLIT",K("CMD","B"),"SPLIT",hold("CLIPS",K("UP_ARROW"),K("DOWN_ARROW"))),
   key("TRIM>",K("OPT","FORWARD_SLASH"),"TRIM TO PH",ZOOM),
   key("DETACH",K("OPT","CMD","B"),"DETACH AUD"),
   key("UNDO",K("CMD","Z"),"UNDO",HISTORY),
   key("REDO",K("CMD","SHIFT","Z"),"REDO"),
   key("DEL",K("BACKSPACE"),"DELETE")]),
 prof("dt-cull","DT CULL",["org.darktable"],"#FFD000",
   knob("PHOTOS",K("LEFT_ARROW"),K("RIGHT_ARROW"),K("F")),[
   key("REJECT",K("R"),"REJECT"),
   key("*1",K("ONE"),"1 STAR"),
   key("*3",K("THREE"),"3 STARS"),
   key("*5",K("FIVE"),"5 STARS",hold("LABEL",K("F1"),K("F3"))),
   key("COPY",K("CMD","C"),"COPY EDIT"),
   key("PASTE",K("CMD","V"),"PASTE EDIT")],
   onEnter=K("L")),
 prof("dt-edit","DT EDIT",["org.darktable"],"#FF8000",
   knob("IMAGES",K("BACKSPACE"),K("SPACE"),K("L")),[
   key("UNDO",K("CMD","Z"),"UNDO",hold("HISTORY",K("CMD","Z"),K("CMD","Y"))),
   key("REDO",K("CMD","Y"),"REDO"),
   key("EXPOSE",K("E"),"EXPOSURE"),
   key("COPY",K("CMD","C"),"COPY EDIT"),
   key("PASTE",K("CMD","V"),"PASTE EDIT"),
   key("S.PSTE",K("CMD","SHIFT","V"),"SEL PASTE")],
   onEnter=K("D")),
 prof("figma","FIGMA",["com.figma.Desktop"],"#A259FF",
   knob("ZOOM",K("CMD","MINUS"),K("CMD","EQUALS"),K("SHIFT","ONE")),[
   key("FRAME",K("F"),"FRAME"),
   key("TEXT",K("T"),"TEXT"),
   key("GROUP",K("CMD","G"),"GROUP"),
   key("COMPNT",K("OPT","CMD","K"),"COMPONENT"),
   key("UNDO",K("CMD","Z"),"UNDO",HISTORY),
   key("FIT",K("SHIFT","TWO"),"ZOOM SEL")]),
 prof("code","CODE",["com.microsoft.VSCode","dev.zed.Zed"],"#00C8FF",
   knob("TABS",K("CMD","SHIFT","LEFT_BRACKET"),K("CMD","SHIFT","RIGHT_BRACKET"),K("CMD","S")),[
   key("PALETE",K("CMD","SHIFT","P"),"PALETTE"),
   key("FILES",K("CMD","P"),"GO TO FILE"),
   key("TERM",K("CTRL","GRAVE_ACCENT"),"TERMINAL"),
   key("CMNT",K("CMD","FORWARD_SLASH"),"COMMENT"),
   key("SEARCH",K("CMD","SHIFT","F"),"SEARCH"),
   key("DEF",K("F12"),"DEFINITION",hold("NAV",K("CTRL","MINUS"),K("CTRL","SHIFT","MINUS")))]),
 prof("xcode","XCODE",["com.apple.dt.Xcode"],"#1E90FF",
   knob("TABS",K("CMD","SHIFT","LEFT_BRACKET"),K("CMD","SHIFT","RIGHT_BRACKET"),K("CMD","S")),[
   key("BUILD",K("CMD","B"),"BUILD"),
   key("RUN",K("CMD","R"),"RUN"),
   key("STOP",K("CMD","PERIOD"),"STOP"),
   key("TEST",K("CMD","U"),"TEST"),
   key("OPEN",K("CMD","SHIFT","O"),"OPEN QUICK"),
   key("CMNT",K("CMD","FORWARD_SLASH"),"COMMENT")]),
 prof("agent","AGENT",["com.t3tools.t3code","com.anthropic.claudefordesktop","com.apple.Terminal"],"#FF5A1F",
   knob("PICK",K("UP_ARROW"),K("DOWN_ARROW"),K("ENTER"),K("PAGE_UP"),K("PAGE_DOWN")),[
   key("YES",K("ONE"),"YES"),
   key("ALWAYS",K("TWO"),"ALWAYS"),
   key("STOP",K("ESCAPE"),"INTERRUPT"),
   key("MODE",K("SHIFT","TAB"),"MODE"),
   key("CONT",{"type":"multi","steps":[{"type":"text","text":"continue"},K("ENTER")],"delayMs":40},"CONTINUE"),
   key("SHOT",K("CTRL","SHIFT","CMD","FOUR"),"SHOT>CLIP")]),
 prof("launch","LAUNCH",[],"#FFFFFF",
   knob("VOLUME",M("VOLUME_DECREMENT"),M("VOLUME_INCREMENT"),M("PLAY_PAUSE")),[
   key("RESOLV",H("open_app","com.blackmagic-design.DaVinciResolve"),"RESOLVE"),
   key("DARKTB",H("open_app","org.darktable"),"DARKTABLE"),
   key("FIGMA",H("open_app","com.figma.Desktop"),"FIGMA"),
   key("ZED",H("open_app","dev.zed.Zed"),"ZED"),
   key("T3",H("open_app","com.t3tools.t3code"),"T3 CODE"),
   key("NOTES",H("open_app","md.obsidian"),"OBSIDIAN")]),
 prof("meet","MEET",[],"#00FF40",
   knob("VOLUME",M("VOLUME_DECREMENT"),M("VOLUME_INCREMENT"),H("mic_toggle")),[
   key("MIC",H("mic_toggle"),"MIC",bind="mic"),
   key("CAM",H("meeting_cam"),"CAMERA",bind="cam"),
   key("VOICE",H("open_app","com.voicenotes.app"),"VOICENOTES"),
   key("CHAT",K("CTRL","CMD","C"),"CHAT"),
   key("SHOT",H("meeting_screenshot"),"SCREENSHOT"),
   key("LEAVE",H("meeting_leave"),"LEAVE",confirm=True)]),
 prof("zoom-web","ZOOM",["us.zoom.xos"],"#2D8CFF",
   knob("VOLUME",M("VOLUME_DECREMENT"),M("VOLUME_INCREMENT"),H("mic_toggle")),[
   key("MIC",H("mic_toggle"),"MIC",bind="mic"),
   key("VIDEO",H("meeting_cam"),"VIDEO",bind="cam"),
   key("HAND",H("meeting_hand"),"HAND"),
   key("CHAT",K("OPT","H"),"CHAT"),
   key("SHOT",H("meeting_screenshot"),"SCREENSHOT"),
   key("LEAVE",H("meeting_leave"),"LEAVE",confirm=True)]),
 prof("browser","BROWSER",BROWSERS,"#FFA000",
   knob("SCROLL",K("UP_ARROW"),K("DOWN_ARROW"),K("CMD","L"),K("PAGE_UP"),K("PAGE_DOWN")),[
   key("PLAY",M("PLAY_PAUSE"),"PLAY/PAUSE",TABS),
   key("CLOSE",K("CMD","W"),"CLOSE TAB"),
   key("REOPEN",K("CMD","SHIFT","T"),"REOPEN"),
   key("BACK",K("CMD","LEFT_BRACKET"),"BACK"),
   key("FWD",K("CMD","RIGHT_BRACKET"),"FORWARD"),
   key("SHOT",K("CMD","SHIFT","FOUR"),"AREA SHOT",ZOOM)]),
 prof("media","MEDIA",["com.apple.Music","com.spotify.client","org.videolan.vlc","com.apple.QuickTimePlayerX","com.apple.TV","com.apple.podcasts"],"#FF2D55",
   knob("VOLUME",M("VOLUME_DECREMENT"),M("VOLUME_INCREMENT"),M("PLAY_PAUSE")),[
   key("PREV",M("SCAN_PREVIOUS_TRACK"),"PREV TRACK"),
   key("PLAY",M("PLAY_PAUSE"),"PLAY/PAUSE"),
   key("NEXT",M("SCAN_NEXT_TRACK"),"NEXT TRACK"),
   key("MUTE",M("MUTE"),"MUTE",bind="speaker"),
   key("STOP",M("STOP"),"STOP",hold("BRIGHT",M("BRIGHTNESS_DECREMENT"),M("BRIGHTNESS_INCREMENT"))),
   key("YT MUS",H("open_url","https://music.youtube.com"),"YT MUSIC")]),
 prof("desktop","DESKTOP",[],"#000000",
   knob("VOLUME",M("VOLUME_DECREMENT"),M("VOLUME_INCREMENT"),M("PLAY_PAUSE")),[
   key("PREV",M("SCAN_PREVIOUS_TRACK"),"PREV"),
   key("NEXT",M("SCAN_NEXT_TRACK"),"NEXT"),
   key("MUTE",M("MUTE"),"MUTE",bind="speaker"),
   key("SHOT",K("CMD","SHIFT","FOUR"),"SCREENSHOT"),
   key("APPS",{"type":"profile","to":"launch"},"LAUNCH"),
   key("SPACES",K("CTRL","UP_ARROW"),"MISSION",hold("SPACES",K("CTRL","LEFT_ARROW"),K("CTRL","RIGHT_ARROW")))]),
]
data={"version":1,"settings":{"brightness":0.15,"fastSpinMs":35,"knobTapMs":450,"doubleTapMs":300,"fallbackProfile":"desktop","autoMeeting":True,"meetingUrls":{"meet.google.com":"meet","zoom.us":"zoom-web","app.zoom.us":"zoom-web"},"meetingDefault":"meet","bootAnimation":True,"screenDimSec":30,"screenSleepSec":120,"screenSaver":"snake","screenOffSec":1800,"ledSleep":True},"profiles":profiles}
for p in profiles:
    assert len(p["name"])<=10, p["name"]
    for k in p["keys"]:
        assert len(k["label"])<=6 and len(k["toast"])<=10, k
with open(os.path.join(HERE,"profiles.default.json"),"w") as f: json.dump(data,f,indent=1)
c=json.dumps(data,separators=(",",":"))
# Minified copy for the device (CIRCUITPY/profiles.json is synced by the app; this is the repo copy).
with open(os.path.join(HERE,"..","firmware","profiles.json"),"w") as f: f.write(c)
print("profiles",len(profiles),"compact bytes",len(c))
