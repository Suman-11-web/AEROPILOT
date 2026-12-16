"""Zero-latency instant desktop commands for AEROPILOT.

Handles common spoken or typed directives (greetings, scroll, tab navigation,
copy/cut/paste, undo/redo, zoom, desktop-first open/quit app, open folders/URLs,
browser search, window controls, shortcuts, type text, drawing sketches, click
at pointer, stop) directly without waiting for an LLM round-trip. Every emitted
command still passes through SafetyEngine.
"""

from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import re
from urllib.parse import quote_plus


@dataclass(frozen=True)
class InstantIntent:
    kind: str
    commands: list[str]
    summary: str
    requires_pointer: bool = False


APP_ALIASES: dict[str, str] = {
    "chrome": "Google Chrome",
    "google chrome": "Google Chrome",
    "safari": "Safari",
    "finder": "Finder",
    "terminal": "Terminal",
    "iterm": "iTerm",
    "iterm2": "iTerm",
    "vscode": "Visual Studio Code",
    "vs code": "Visual Studio Code",
    "visual studio code": "Visual Studio Code",
    "code": "Visual Studio Code",
    "cursor": "Cursor",
    "android studio": "Android Studio",
    "xcode": "Xcode",
    "whatsapp": "WhatsApp",
    "whatsapp desktop": "WhatsApp",
    "discord": "Discord",
    "telegram": "Telegram",
    "zoom": "zoom.us",
    "notion": "Notion",
    "figma": "Figma",
    "postman": "Postman",
    "docker": "Docker",
    "notes": "Notes",
    "calculator": "Calculator",
    "settings": "System Settings",
    "system settings": "System Settings",
    "music": "Music",
    "spotify": "Spotify",
    "slack": "Slack",
    "messages": "Messages",
    "mail": "Mail",
    "calendar": "Calendar",
    "preview": "Preview",
    "activity monitor": "Activity Monitor",
    "facetime": "FaceTime",
    "photos": "Photos",
    "pages": "Pages",
    "numbers": "Numbers",
    "keynote": "Keynote",
    "vlc": "VLC",
    "obs": "OBS",
    "arc": "Arc",
    "firefox": "Firefox",
    "brave": "Brave Browser",
}

# Only web-only destinations or explicit "web" requests live here;
# installed desktop apps (e.g. WhatsApp, Slack, Spotify, Discord) always win first.
SITE_URLS: dict[str, str] = {
    "instagram": "https://www.instagram.com",
    "youtube": "https://www.youtube.com",
    "google": "https://www.google.com",
    "github": "https://github.com",
    "gmail": "https://mail.google.com",
    "email": "https://mail.google.com",
    "mail": "https://mail.google.com",
    "twitter": "https://x.com",
    "x": "https://x.com",
    "linkedin": "https://www.linkedin.com",
    "reddit": "https://www.reddit.com",
    "whatsapp web": "https://web.whatsapp.com",
    "chatgpt": "https://chatgpt.com",
    "gemini": "https://gemini.google.com",
}

FOLDER_ALIASES: dict[str, str] = {
    "downloads": "~/Downloads",
    "downloads folder": "~/Downloads",
    "desktop": "~/Desktop",
    "desktop folder": "~/Desktop",
    "documents": "~/Documents",
    "documents folder": "~/Documents",
    "pictures": "~/Pictures",
    "movies": "~/Movies",
    "home": "~",
    "home folder": "~",
    "applications": "/Applications",
}

_APP_DIRS = (
    "/Applications",
    "/Applications/Utilities",
    "/System/Applications",
    "/System/Applications/Utilities",
    os.path.expanduser("~/Applications"),
    os.path.expanduser("~/Applications/Chrome Apps.localized"),
    os.path.expanduser("~/Applications/Safari Apps"),
)


def find_installed_mac_app(raw: str) -> str | None:
    """Return the canonical installed macOS .app display name if present on disk."""
    cleaned = " ".join(raw.strip().split())
    if not cleaned:
        return None
    alias = APP_ALIASES.get(cleaned.lower(), cleaned)
    want_names = {
        cleaned.lower(),
        f"{cleaned.lower()}.app",
        alias.lower(),
        f"{alias.lower()}.app",
    }
    for directory in _APP_DIRS:
        if not os.path.isdir(directory):
            continue
        try:
            for entry in os.listdir(directory):
                low = entry.lower()
                if not low.endswith(".app"):
                    continue
                stem = low[:-4]
                if low in want_names or stem in want_names:
                    return Path(entry).stem
        except OSError:
            continue
    return None


def resolve_app_name(raw: str) -> str:
    cleaned = " ".join(raw.strip().split())
    installed = find_installed_mac_app(cleaned)
    if installed:
        return installed
    return APP_ALIASES.get(cleaned.lower(), cleaned)


_PATTERNS: list[tuple[re.Pattern[str], str, list[str], str]] = [
    (re.compile(r"^(hello|hi|hey|hey\s+aero(?:pilot)?|hi\s+aero(?:pilot)?|hello\s+aero(?:pilot)?|good\s+(morning|afternoon|evening))$", re.I),
     "greeting",
     ['say "Hey! AeroPilot here and ready to help. What would you like to do on your Mac?"'],
     "Hey! AeroPilot here and ready to help."),
    (re.compile(r"^(?:how\s+are\s+you(?:\s+doing)?|what'?s\s+up|how'?s\s+it\s+going)$", re.I),
     "smalltalk_how",
     ['say "Doing great and ready to roll! Tell me what app to open, what to search, or how to arrange your windows."'],
     "Doing great and ready to roll!"),
    (re.compile(r"^(?:who\s+are\s+you|what\s+is\s+your\s+name|what\s+can\s+you\s+do)$", re.I),
     "smalltalk_who",
     ['say "I am AeroPilot, your hands-free macOS companion. I can launch apps via Dock or Spotlight, tile and minimize windows, search inside YouTube or any app, compose emails, and answer questions about your screen."'],
     "I am AeroPilot, your hands-free macOS companion."),
    (re.compile(r"^(?:thanks|thank\s+you|awesome|nice|great\s+job|good\s+job|cool)$", re.I),
     "smalltalk_thanks",
     ['say "Anytime! Just let me know what is next."'],
     "Anytime! Just let me know what is next."),
    (re.compile(r"^(quit|exit|close|shut\s*down|kill)\s+(yourself|self|aeropilot|aero\s*pilot)$", re.I),
     "quit_self", ["quit_self"], "Closing AeroPilot now."),
    (re.compile(r"^(?:disable|hide|turn\s+off|remove|stop)\s+(?:your\s+|the\s+|my\s+|aeropilot\s+)?cursor$", re.I),
     "cursor_off", ["cursor off"], "Cursor disabled."),
    (re.compile(r"^(?:enable|show|turn\s+on|activate)\s+(?:your\s+|the\s+|my\s+|aeropilot\s+)?cursor$", re.I),
     "cursor_on", ["cursor on"], "Cursor enabled."),
    (re.compile(r"^(?:take\s+(?:a\s+)?|capture\s+(?:a\s+)?|save\s+(?:a\s+)?)?screenshot(?:\s+now)?$", re.I),
     "screenshot", ["screenshot"], "Taking a screenshot."),
    (re.compile(r"^(?:start|begin|enable)\s+(?:a\s+)?screen\s*record(?:ing)?$|^record\s+(?:my\s+|the\s+)?screen$", re.I),
     "screen_record_start", ["screen_record start"], "Starting screen recording."),
    (re.compile(r"^(?:stop|end|finish|disable)\s+(?:the\s+)?screen\s*record(?:ing)?$|^stop\s+recording(?:\s+screen)?$", re.I),
     "screen_record_stop", ["screen_record stop"], "Stopping screen recording."),
    (re.compile(r"^close\s+(?:this\s+|the\s+|current\s+)?window$", re.I),
     "window_close", ["window close"], "Closing window."),
    (re.compile(r"^(?:check\s+|what(?:'s|\s+is)\s+(?:my\s+|the\s+)?|tell\s+me\s+(?:my\s+|the\s+)?)?(?:mac\s+)?battery(?:\s+percentage|\s+level|\s+status|\s+now)?$", re.I),
     "sysinfo_battery", ["sysinfo battery"], "Battery status"),
    (re.compile(r"^(?:what(?:'s|\s+is)?\s+(?:the\s+)?time(?:\s+is\s+it|\s+now|\s+right\s+now)?|check\s+(?:the\s+)?time|current\s+time|tell\s+me\s+(?:the\s+)?time(?:\s+now)?|time\s+now)$", re.I),
     "sysinfo_time", ["sysinfo time"], "Current time"),
    (re.compile(r"^(?:what(?:'s|\s+is)?\s+(?:today'?s\s+|the\s+)?date(?:\s+today|\s+now)?|check\s+(?:the\s+)?date|what\s+day\s+is\s+it(?:\s+today)?)$", re.I),
     "sysinfo_date", ["sysinfo date"], "Today's date"),
    (re.compile(r"^(?:check|list|show|what(?:\s+are)?|which|tell\s+me)\s+(?:all\s+)?(?:the\s+|my\s+)?(?:(?:background|bg|currently)\s+)*(?:running\s+)?(?:app|apps|application|applications)(?:\s+(?:are\s+)?(?:running|open|active))?(?:\s+(?:in\s+(?:the\s+)?(?:background|bg)))?$", re.I),
     "sysinfo_running_apps", ["sysinfo running_apps"], "Running applications"),
    (re.compile(r"^(?:enable\s+|activate\s+|switch\s+to\s+|start\s+)?coding\s+mode$", re.I),
     "workspace_coding", ["workspace coding"], "Activated Coding Mode workspace."),
    (re.compile(r"^(?:enable\s+|activate\s+|switch\s+to\s+|start\s+)?focus\s+mode$", re.I),
     "workspace_focus", ["workspace focus"], "Activated Focus Mode workspace."),
    (re.compile(r"^(?:enable\s+|activate\s+)?split\s+screen(\s+mode)?$", re.I),
     "workspace_split", ["workspace split"], "Tiled active windows into Split Screen."),
    (re.compile(r"^(?:enable\s+|activate\s+|switch\s+to\s+)?browser\s+mode$", re.I),
     "workspace_browser", ["workspace browser"], "Activated Browser Mode workspace."),
    (re.compile(r"^(?:fix|correct|proofread|improve)\s+(?:the\s+)?(?:grammar\s+(?:in|of)\s+)?(?:my\s+)?clipboard$", re.I),
     "clipboard_grammar", ["clipboard fix_grammar"], "Fixing grammar in clipboard"),
    (re.compile(r"^summarize\s+(?:my\s+|the\s+)?clipboard$", re.I),
     "clipboard_summarize", ["clipboard summarize"], "Summarizing clipboard"),
    (re.compile(r"^(?:convert|export)\s+(?:this\s+|the\s+)?(?:selected\s+)?image(?:s)?\s+to\s+png$", re.I),
     "finder_convert_png", ["finder_action convert_png"], "Converting selected image to PNG"),
    (re.compile(r"^(?:zip|compress|archive)\s+(?:these\s+|the\s+)?(?:selected\s+)?(?:file|files|folder|folders|items)$", re.I),
     "finder_zip", ["finder_action zip"], "Zipping selected Finder files"),
    (re.compile(r"^(?:stop\s+learning|stop\s+recording(\s+routine)?|save\s+routine|finish\s+routine)$", re.I),
     "routine_stop", ['routine stop ""'], "Saved recorded routine"),
    (re.compile(r"^(?:list|show)\s+(?:my\s+|all\s+)?routines$", re.I),
     "routine_list", ['routine list ""'], "Listing saved routines"),
    (re.compile(r"^(turn\s+on|enable)\s+(wi-?fi|wifi)$", re.I),
     "wifi_on", ["sysctrl wifi on"], "Turning Wi-Fi on."),
    (re.compile(r"^(turn\s+off|disable)\s+(wi-?fi|wifi)$", re.I),
     "wifi_off", ["sysctrl wifi off"], "Turning Wi-Fi off."),
    (re.compile(r"^(check\s+)?(wi-?fi|wifi)(\s+status)?$", re.I),
     "wifi_status", ["sysinfo wifi"], "Checking Wi-Fi status..."),
    (re.compile(r"^(turn\s+on|enable)\s+bluetooth$", re.I),
     "bt_on", ["sysctrl bluetooth on"], "Turning Bluetooth on."),
    (re.compile(r"^(turn\s+off|disable)\s+bluetooth$", re.I),
     "bt_off", ["sysctrl bluetooth off"], "Turning Bluetooth off."),
    (re.compile(r"^(check\s+)?bluetooth(\s+status)?$", re.I),
     "bt_status", ["sysinfo bluetooth"], "Checking Bluetooth status..."),
    (re.compile(r"^(increase|turn\s+up|raise)\s+(the\s+)?volume|volume\s+up$", re.I),
     "vol_up", ["sysctrl volume up"], "Increasing volume."),
    (re.compile(r"^(decrease|lower|turn\s+down)\s+(the\s+)?volume|volume\s+down$", re.I),
     "vol_down", ["sysctrl volume down"], "Decreasing volume."),
    (re.compile(r"^(mute|mute\s+(the\s+)?(volume|audio|sound))$", re.I),
     "vol_mute", ["sysctrl volume mute"], "Muting audio."),
    (re.compile(r"^(unmute|unmute\s+(the\s+)?(volume|audio|sound))$", re.I),
     "vol_unmute", ["sysctrl volume unmute"], "Unmuting audio."),
    (re.compile(r"^(check\s+|what\s+is\s+(the\s+)?)?volume(\s+level)?$", re.I),
     "vol_status", ["sysinfo volume"], "Checking volume..."),
    (re.compile(r"^(increase|turn\s+up|raise)\s+(the\s+)?brightness|brightness\s+up$", re.I),
     "bright_up", ["sysctrl brightness up"], "Increasing brightness."),
    (re.compile(r"^(decrease|lower|turn\s+down)\s+(the\s+)?brightness|brightness\s+down$", re.I),
     "bright_down", ["sysctrl brightness down"], "Decreasing brightness."),
    (re.compile(r"^(scroll|page)\s+down(\s+more)?$", re.I), "scroll_down", ["scroll down 6 500 500"], "Scrolled down"),
    (re.compile(r"^(scroll|page)\s+up(\s+more)?$", re.I), "scroll_up", ["scroll up 6 500 500"], "Scrolled up"),
    (re.compile(r"^scroll\s+left$", re.I), "scroll_left", ["scroll left 6 500 500"], "Scrolled left"),
    (re.compile(r"^scroll\s+right$", re.I), "scroll_right", ["scroll right 6 500 500"], "Scrolled right"),
    (re.compile(r"^next\s+tab$", re.I), "next_tab", ["hotkey cmd+shift+]"], "Switched to next tab"),
    (re.compile(r"^(previous|prev|last)\s+tab$", re.I), "prev_tab", ["hotkey cmd+shift+["], "Switched to previous tab"),
    (re.compile(r"^new\s+tab$", re.I), "new_tab", ["hotkey cmd+t"], "Opened new tab"),
    (re.compile(r"^close\s+tab$", re.I), "close_tab", ["hotkey cmd+w"], "Closed current tab"),
    (re.compile(r"^new\s+window$", re.I), "new_window", ["hotkey cmd+n"], "Opened new window"),
    (re.compile(r"^minimi[sz]e(?:\s+(?:this|the|current|active))?(?:\s+(?:window|app))?$", re.I), "minimize", ["window minimize"], "Got it, minimized the window for you."),
    (re.compile(r"^(?:maximi[sz]e|full\s*screen)(?:\s+(?:this|the|current|active))?(?:\s+(?:window|app))?$", re.I), "maximize", ["window maximize"], "Expanded the window to full screen."),
    (re.compile(r"^restore(?:\s+(?:this|the|current|active))?(?:\s+(?:window|app))?$", re.I), "restore", ["window restore"], "Restored the window for you."),
    (re.compile(r"^(go\s+)?back$", re.I), "nav_back", ["hotkey cmd+["], "Went back."),
    (re.compile(r"^(go\s+)?forward$", re.I), "nav_forward", ["hotkey cmd+]"], "Went forward."),
    (re.compile(r"^(reload|refresh)(\s+page)?$", re.I), "reload", ["hotkey cmd+r"], "Refreshed the page."),
    (re.compile(r"^copy\s+all(?:\s+text)?$", re.I), "copy_all", ["hotkey cmd+a", "wait 120", "hotkey cmd+c"], "Copied everything to your clipboard."),
    (re.compile(r"^copy(?:\s+(?:that|this|it|text|the\s+text|this\s+text|selected(?:\s+text)?|selection))?$", re.I), "copy", ["hotkey cmd+c"], "Copied that to your clipboard."),
    (re.compile(r"^cut(?:\s+(?:that|this|it|text|the\s+text|this\s+text|selected(?:\s+text)?|selection))?$", re.I), "cut", ["hotkey cmd+x"], "Cut that to your clipboard."),
    (re.compile(r"^paste(?:\s+(?:that|this|it|here|text|the\s+text|clipboard|from\s+clipboard))?$", re.I), "paste", ["hotkey cmd+v"], "Pasted from your clipboard."),
    (re.compile(r"^undo(\s+that)?$", re.I), "undo", ["hotkey cmd+z"], "Undid that for you."),
    (re.compile(r"^redo(\s+that)?$", re.I), "redo", ["hotkey cmd+shift+z"], "Redid that for you."),
    (re.compile(r"^select\s+all(?:\s+text)?$", re.I), "select_all", ["hotkey cmd+a"], "Selected everything."),
    (re.compile(r"^zoom\s+in$", re.I), "zoom_in", ["hotkey cmd+="], "Zoomed in."),
    (re.compile(r"^zoom\s+out$", re.I), "zoom_out", ["hotkey cmd+-"], "Zoomed out."),
    (re.compile(r"^(find|search\s+page)$", re.I), "find", ["hotkey cmd+f"], "Opened Find."),
    (re.compile(r"^(?:compose|write|start|new)\s+(?:a\s+|an\s+|new\s+)?(?:email|mail)$", re.I), "compose_email", ['click_element "Compose"'], "Opening a fresh email composer for you."),
    (re.compile(r"^send\s+(?:this\s+|the\s+)?(?:email|mail)$", re.I), "send_email", ['click_element "Send"'], "Clicking Send now."),
    (re.compile(r"^clear\s+(drawings?|overlay|screen|annotations?)$", re.I), "clear_draw", ["annotate clear", 'say "Cleared all drawings."'], "Cleared all drawings."),
    (re.compile(r"^press\s+(enter|return)$", re.I), "return", ["hotkey return"], "Pressed Return."),
    (re.compile(r"^press\s+escape$", re.I), "escape", ["hotkey escape"], "Pressed Escape."),
]

_OPEN_AND_SEARCH_RE = re.compile(
    r"^(?:open|launch)\s+(google\s+chrome|chrome|safari|arc|firefox|brave)\s+(?:and\s+)?(?:search(?:\s+for)?|go\s+to|open)\s+(.+)$",
    re.I,
)
_SEARCH_BROWSER_RE = re.compile(
    r"^(?:google\s+(.+?)(?:\s+(?:on|in)\s+(google\s+chrome|chrome|safari|arc|firefox|brave))?|search(?:\s+for)?\s+(.+?)\s+(?:on|in)\s+(google\s+chrome|chrome|safari|arc|firefox|brave))$",
    re.I,
)
_SEARCH_IN_APP_RE = re.compile(
    r"^(?:(?:in|on)\s+(?:youtube|this\s+app|this\s+window|here|the\s+app)\s+search(?:\s+for)?\s+(.+)|search(?:\s+for)?\s+(.+?)(?:\s+(?:on|in)\s+(?:youtube|this\s+app|this\s+window|here|the\s+app))?)$",
    re.I,
)
_COMPOSE_EMAIL_DETAILS_RE = re.compile(
    r"^(?:compose|write|send|draft)\s+(?:a\s+|an\s+|new\s+)?(?:email|mail)\s+to\s+([^\s,;]+(?:\s+[^\s,;]+)?)(?:\s+(?:with\s+)?subject\s+(.+?))?(?:\s+(?:body|message|saying)\s+(.+))?$",
    re.I,
)
_FILL_FIELD_RE = re.compile(
    r"^(?:fill(?:\s+in)?|set)\s+(?:the\s+)?(.+?)(?:\s+field|\s+box)?\s+(?:with|to|as)\s+(.+)$",
    re.I,
)
_ENTER_IN_FIELD_RE = re.compile(
    r"^(?:enter|type|put|write)\s+(.+?)\s+(?:in|into)\s+(?:the\s+)?(.+?)(?:\s+field|\s+box)?$",
    re.I,
)
_OPEN_SITE_IN_BROWSER_RE = re.compile(
    r"^(?:open|go\s+to)\s+(.+?)\s+(?:in|on)\s+(google\s+chrome|chrome|safari|arc|firefox|brave)$",
    re.I,
)
_RUN_TERMINAL_RE = re.compile(
    r"^(?:(?:run|execute)\s+(.+?)\s+(?:command\s+)?in\s+terminal|in\s+terminal\s+(?:run|execute)\s+(.+))$",
    re.I,
)
_SET_VOLUME_RE = re.compile(r"^(?:set\s+)?volume\s+(?:to\s+)?(\d{1,3})%?$", re.I)
_SET_BRIGHTNESS_RE = re.compile(r"^(?:set\s+)?brightness\s+(?:to\s+)?(\d{1,3})%?$", re.I)
_FORCE_QUIT_APP_RE = re.compile(r"^force\s+(?:quit|close)\s+([A-Za-z0-9][A-Za-z0-9 ._-]{1,60})$", re.I)
_QUIT_APP_RE = re.compile(r"^(?:quit|close|exit)\s+([A-Za-z0-9][A-Za-z0-9 ._-]{1,60})$", re.I)
_OPEN_APP_RE = re.compile(r"^(?:open|switch\s+to|focus|launch)\s+([A-Za-z0-9][A-Za-z0-9 ._-]{1,60})$", re.I)
_DRAW_RE = re.compile(r"^(?:draw|sketch|paint)\s+(?:a\s+|an\s+)?(.{1,60})$", re.I)
_TYPE_RE = re.compile(r"^type\s+(.{1,200})$", re.I)
_PRESS_COMBO_RE = re.compile(r"^press\s+(command|cmd|control|ctrl|option|alt|shift)\s+([a-z0-9])$", re.I)
_STOP_RE = re.compile(r"^(stop|halt|cancel|abort|never\s*mind|freeze)$", re.I)
_CLICK_HERE_RE = re.compile(r"^(click|tap)(\s+here|\s+this)?$", re.I)
_CLICK_LABEL_RE = re.compile(
    r"^(?:click|tap|press\s+the)\s+(?:on\s+)?(?:the\s+)?(.+?)(?:\s+(?:button|btn|link|icon|tab|field|box))?$",
    re.I,
)
_SCREEN_QA_RE = re.compile(
    r"^(?:what(?:'s|\s+is)\s+on\s+(?:my\s+|the\s+)?screen|describe\s+(?:my\s+|the\s+)?screen|"
    r"explain\s+(?:this|the)\s+(?:error|code|screen|page|window)|"
    r"summarize\s+(?:this|the)\s+(?:page|pdf|article|document|window|screen|email|chat)|"
    r"draft\s+a\s+reply(?:\s+to\s+this)?|read\s+(?:my\s+|the\s+)?screen)(?:\s*.*)$",
    re.I,
)
_LEARN_ROUTINE_RE = re.compile(
    r"^(?:learn|record)\s+(?:this\s+|a\s+)?routine[:\s]+(.{1,60})$",
    re.I,
)
_RUN_ROUTINE_RE = re.compile(
    r"^(?:run|play|execute|start)\s+(?:the\s+)?routine[:\s]+(.{1,60})$",
    re.I,
)
_POS_GROUP = r"(top\s*left|top\s*right|bottom\s*left|bottom\s*right|left(?:\s+half|\s+side)?|right(?:\s+half|\s+side)?|top(?:\s+half)?|bottom(?:\s+half)?|center|full\s*screen|maximize)"
_WINDOW_ARRANGE_RE = re.compile(
    rf"^(?:arrange|move|snap|align|put|place|tile|position)\s+(?:(?:the|my|this|current|active)\s+)?(.+?)\s+(?:(?:in|to|at|on)\s+)?(?:the\s+)?{_POS_GROUP}$",
    re.I,
)
_WINDOW_ALIGN_SHORT_RE = re.compile(
    rf"^(?:(?:arrange|move|snap|align|put|keep|place|tile|position)\s+(?:(?:this|the|current|active)\s+)?(?:(?:window|app)\s+)?(?:(?:in|to|at|on)\s+)?(?:the\s+)?|window\s+)?{_POS_GROUP}(?:\s+window)?$",
    re.I,
)
_WINDOW_RESTORE_RE = re.compile(
    r"^(?:open\s+minimi[sz]ed|restore\s+minimi[sz]ed|unminimi[sz]e|restore)\s+(?:the\s+)?([A-Za-z0-9][A-Za-z0-9 ._-]{1,50}?)(?:\s+(?:app|window))?$",
    re.I,
)
_MINIMIZE_APP_RE = re.compile(
    r"^minimi[sz]e\s+(?:the\s+)?([A-Za-z0-9][A-Za-z0-9 ._-]{1,50}?)(?:\s+(?:app|window))?$",
    re.I,
)
_CHAIN_SPLIT_RE = re.compile(r"\s*(?:,\s*then\s+|\s+and\s+then\s+|\s+then\s+)\s*", re.I)


def is_stop_utterance(text: str) -> bool:
    """Return True if spoken or typed text is an immediate stop directive."""
    cleaned = re.sub(r"[.!?,]+$", "", text.strip())
    return bool(_STOP_RE.match(cleaned))


def _normalize_window_pos(raw: str) -> str:
    raw_pos = re.sub(r"\s+", "_", raw.strip().lower())
    pos_map = {
        "left_half": "left", "left_side": "left",
        "right_half": "right", "right_side": "right",
        "top_half": "top", "bottom_half": "bottom",
        "full_screen": "maximize", "fullscreen": "maximize",
    }
    return pos_map.get(raw_pos, raw_pos)


def _build_url_for_query(query: str, *, force_search: bool = False) -> str:
    q = query.strip()
    low = q.lower()
    if not force_search:
        if low in SITE_URLS:
            return SITE_URLS[low]
        if "." in q and " " not in q:
            return q if q.startswith(("http://", "https://")) else f"https://{q}"
    return f"https://www.google.com/search?q={quote_plus(q)}"


def match_instant_command(
    text: str,
    pointer_norm: tuple[int, int] | None = None,
    _allow_chain: bool = True,
) -> InstantIntent | None:
    """Match a short command into zero-latency DSL lines, or None if planner is needed."""
    cleaned = re.sub(r"[.!?,]+$", "", " ".join(text.strip().split()))
    if not cleaned:
        return None

    # Natural multi-step chains: "open vs code, then run ls in terminal"
    if _allow_chain and _CHAIN_SPLIT_RE.search(cleaned):
        parts = [p.strip() for p in _CHAIN_SPLIT_RE.split(cleaned) if p.strip()]
        if 2 <= len(parts) <= 5:
            sub_intents = [match_instant_command(p, pointer_norm=pointer_norm, _allow_chain=False) for p in parts]
            if all(si is not None for si in sub_intents):
                chained_cmds: list[str] = []
                summaries: list[str] = []
                for idx, si in enumerate(sub_intents):
                    assert si is not None
                    if idx > 0:
                        chained_cmds.append("wait 550")
                    chained_cmds.extend(si.commands)
                    summaries.append(si.summary)
                return InstantIntent(
                    kind="multi_step_chain",
                    commands=chained_cmds,
                    summary=" → ".join(summaries),
                )

    if _CLICK_HERE_RE.match(cleaned):
        x, y = pointer_norm if pointer_norm is not None else (500, 500)
        return InstantIntent(
            kind="click_here",
            commands=[f"click {x} {y}"],
            summary=f"Clicked at ({x}, {y})",
            requires_pointer=True,
        )

    # Teachable routines: "learn this routine: Morning setup" / "run routine Morning setup"
    m_learn = _LEARN_ROUTINE_RE.match(cleaned)
    if m_learn:
        rname = m_learn.group(1).strip().strip('"').strip("'")
        return InstantIntent(
            kind="routine_start",
            commands=[f'routine start "{rname}"'],
            summary=f"Learning routine {rname}",
        )

    m_run_r = _RUN_ROUTINE_RE.match(cleaned)
    if m_run_r:
        rname = m_run_r.group(1).strip().strip('"').strip("'")
        return InstantIntent(
            kind="routine_run",
            commands=[f'routine run "{rname}"'],
            summary=f"Running routine {rname}",
        )

    # Screen-Aware Q&A: "what's on my screen", "explain this error", "summarize this page"
    if _SCREEN_QA_RE.match(cleaned):
        safe_q = cleaned.replace('"', "'")
        return InstantIntent(
            kind="screen_qa",
            commands=[f'screen_qa "{safe_q}"'],
            summary="Analyzing your screen",
        )

    # Short window alignment: "align left", "move right", "top left", "snap bottom right", "align window left"
    m_align_short = _WINDOW_ALIGN_SHORT_RE.match(cleaned)
    if m_align_short and cleaned.lower() not in ("maximize", "full screen", "fullscreen", "center"):
        pos = _normalize_window_pos(m_align_short.group(1))
        return InstantIntent(
            kind="window_arrange",
            commands=[f'window_arrange {pos} ""'],
            summary=f"Arranged active window to {pos.replace('_', ' ')}.",
        )

    # Window arrangement: "arrange whatsapp in top left", "move chrome to bottom right", "align safari left"
    m_arr = _WINDOW_ARRANGE_RE.match(cleaned)
    if m_arr:
        raw_target = m_arr.group(1).strip()
        pos = _normalize_window_pos(m_arr.group(2))
        clean_target = re.sub(r"\s+(?:app|window)$", "", raw_target, flags=re.I).strip()
        app_arg = "" if clean_target.lower() in ("window", "app", "this", "current", "active", "this window", "current window", "this app") else resolve_app_name(clean_target)
        label = app_arg or "active window"
        return InstantIntent(
            kind="window_arrange",
            commands=[f'window_arrange {pos} "{app_arg}"'],
            summary=f"Arranged {label} to {pos.replace('_', ' ')}.",
        )

    # Open / restore minimized app window: "open minimized whatsapp", "restore chrome"
    m_rest = _WINDOW_RESTORE_RE.match(cleaned)
    if m_rest:
        raw_app = m_rest.group(1).strip()
        if raw_app.lower() not in ("window", "this", "current", "active", "app"):
            app_name = resolve_app_name(raw_app)
            return InstantIntent(
                kind="window_restore",
                commands=[f'window_restore "{app_name}"'],
                summary=f"Restoring minimized {app_name}.",
            )

    # Minimize named app: "minimize whatsapp", "minimize chrome"
    m_min_app = _MINIMIZE_APP_RE.match(cleaned)
    if m_min_app:
        raw_app = m_min_app.group(1).strip()
        if raw_app.lower() not in ("window", "this", "current", "active", "app", "this window", "this app", "current window"):
            app_name = resolve_app_name(raw_app)
            return InstantIntent(
                kind="window_minimize_app",
                commands=[f'window minimize "{app_name}"'],
                summary=f"Minimizing {app_name}.",
            )

    for pattern, kind, cmds, summary in _PATTERNS:
        if pattern.match(cleaned):
            resolved = list(cmds)
            if pointer_norm is not None and resolved and resolved[0].startswith("scroll "):
                parts = resolved[0].split()
                if len(parts) == 5:
                    resolved[0] = f"scroll {parts[1]} {parts[2]} {pointer_norm[0]} {pointer_norm[1]}"
            return InstantIntent(kind=kind, commands=resolved, summary=summary)

    # Compose email with details: "compose email to alice@example.com subject Hello body How are you"
    m_email = _COMPOSE_EMAIL_DETAILS_RE.match(cleaned)
    if m_email:
        to_addr = (m_email.group(1) or "").strip().replace('"', "'")
        subj = (m_email.group(2) or "").strip().replace('"', "'")
        body = (m_email.group(3) or "").strip().replace('"', "'")
        cmds = ['click_element "Compose"', "wait 900"]
        if to_addr:
            cmds.append(f'fill_field "To" "{to_addr}"')
            cmds.append("wait 250")
        if subj:
            cmds.append(f'fill_field "Subject" "{subj}"')
            cmds.append("wait 250")
        if body:
            cmds.append(f'fill_field "Message Body" "{body}"')
        return InstantIntent(
            kind="compose_email_details",
            commands=cmds,
            summary=f"Composing email to {to_addr}.",
        )

    # Fill form field: "fill subject with Project Update", "fill to with john@example.com"
    m_fill = _FILL_FIELD_RE.match(cleaned)
    if m_fill:
        field_lbl = m_fill.group(1).strip().strip('"').strip("'").replace('"', "'")
        val = m_fill.group(2).strip().strip('"').strip("'").replace('"', "'")
        if field_lbl.lower() not in ("volume", "brightness"):
            return InstantIntent(
                kind="fill_field",
                commands=[f'fill_field "{field_lbl}" "{val}"'],
                summary=f"Filling {field_lbl}.",
            )

    # Enter / Type in field: "enter hello@gmail.com in to", "type python in search"
    m_enter = _ENTER_IN_FIELD_RE.match(cleaned)
    if m_enter:
        val = m_enter.group(1).strip().strip('"').strip("'").replace('"', "'")
        field_lbl = m_enter.group(2).strip().strip('"').strip("'").replace('"', "'")
        if field_lbl.lower() not in ("terminal",):
            return InstantIntent(
                kind="fill_field",
                commands=[f'fill_field "{field_lbl}" "{val}"'],
                summary=f"Entering text in {field_lbl}.",
            )

    # Explicit browser + search: "open google chrome search Instagram"
    m_search = _OPEN_AND_SEARCH_RE.match(cleaned)
    if m_search:
        browser = resolve_app_name(m_search.group(1))
        query = m_search.group(2).strip()
        is_search = "search" in cleaned.lower()
        url = _build_url_for_query(query, force_search=is_search)
        return InstantIntent(
            kind="open_and_search",
            commands=[
                f'open_url "{url}" "{browser}"',
                f'say "Opened {browser} and searched for {query}."',
            ],
            summary=f"Opened {browser} and searched for {query}.",
        )

    # Explicit browser web search: "search Instagram in Safari" or "google SwiftUI"
    m_web = _SEARCH_BROWSER_RE.match(cleaned)
    if m_web:
        query = (m_web.group(1) or m_web.group(3) or "").strip()
        raw_browser = m_web.group(2) or m_web.group(4)
        browser = resolve_app_name(raw_browser) if raw_browser else "Safari"
        url = _build_url_for_query(query, force_search=True)
        return InstantIntent(
            kind="search_web",
            commands=[
                f'open_url "{url}" "{browser}"',
                f'say "Searching for {query} in {browser}."',
            ],
            summary=f"Searching for {query} in {browser}.",
        )

    # In-app search: "search python" or "in youtube search python" searches inside the active window
    m_in_app = _SEARCH_IN_APP_RE.match(cleaned)
    if m_in_app:
        query = (m_in_app.group(1) or m_in_app.group(2) or "").strip().replace('"', "'")
        if query:
            return InstantIntent(
                kind="search_in_app",
                commands=[f'search_in_app "{query}"'],
                summary=f"Got it — searching for {query} right here.",
            )

    # Explicit site in browser: "open Instagram in Safari"
    m_site_browser = _OPEN_SITE_IN_BROWSER_RE.match(cleaned)
    if m_site_browser:
        target = m_site_browser.group(1).strip()
        browser = resolve_app_name(m_site_browser.group(2))
        url = _build_url_for_query(target, force_search=False)
        return InstantIntent(
            kind="open_site_in_browser",
            commands=[
                f'open_url "{url}" "{browser}"',
                f'say "Opening {target} in {browser}."',
            ],
            summary=f"Opening {target} in {browser}.",
        )

    # Draw / Sketch on transparent overlay: "draw elephant", "draw star"
    m_draw = _DRAW_RE.match(cleaned)
    if m_draw:
        subject = m_draw.group(1).strip()
        return InstantIntent(
            kind="draw_sketch",
            commands=[
                f'annotate sketch "{subject}"',
                f'say "Drawing {subject} on your screen with my cursor."',
            ],
            summary=f"Drawing {subject} on your screen.",
        )

    # Run command in Terminal: "run ls command in terminal", "run git status in terminal"
    m_term = _RUN_TERMINAL_RE.match(cleaned)
    if m_term:
        shell_cmd = (m_term.group(1) or m_term.group(2) or "").strip()
        if shell_cmd:
            return InstantIntent(
                kind="run_terminal",
                commands=[f'run_terminal "{shell_cmd}"'],
                summary=f"Running {shell_cmd} in Terminal.",
            )

    # Set exact volume percentage: "set volume to 50" / "volume 80"
    m_vol = _SET_VOLUME_RE.match(cleaned)
    if m_vol:
        lvl = max(0, min(100, int(m_vol.group(1))))
        return InstantIntent(
            kind="set_volume",
            commands=[f"sysctrl volume {lvl}"],
            summary=f"Set volume to {lvl}%.",
        )

    # Set exact brightness percentage: "set brightness to 70" / "brightness 50"
    m_br = _SET_BRIGHTNESS_RE.match(cleaned)
    if m_br:
        lvl = max(0, min(100, int(m_br.group(1))))
        return InstantIntent(
            kind="set_brightness",
            commands=[f"sysctrl brightness {lvl}"],
            summary=f"Set brightness to {lvl}%.",
        )

    # Force quit application (including background apps)
    m_fquit = _FORCE_QUIT_APP_RE.match(cleaned)
    if m_fquit:
        app_name = resolve_app_name(m_fquit.group(1).strip())
        return InstantIntent(
            kind="quit_app",
            commands=[f'quit_app "{app_name}" force'],
            summary=f"Force quitting {app_name}.",
        )

    # Quit / Close application (including background apps): "quit android studio", "close whatsapp"
    m_quit = _QUIT_APP_RE.match(cleaned)
    if m_quit:
        raw_target = m_quit.group(1).strip()
        if raw_target.lower() not in ("tab", "window", "yourself", "self", "aeropilot"):
            app_name = resolve_app_name(raw_target)
            return InstantIntent(
                kind="quit_app",
                commands=[f'quit_app "{app_name}"'],
                summary=f"Quitting {app_name}.",
            )

    # Type text: "type hello world"
    m_type = _TYPE_RE.match(cleaned)
    if m_type:
        body = m_type.group(1)
        return InstantIntent(
            kind="type_text",
            commands=[f'type "{body}"'],
            summary=f'Typed "{body}"',
        )

    # Press shortcut: "press command t"
    m_combo = _PRESS_COMBO_RE.match(cleaned)
    if m_combo:
        mod_map = {"command": "cmd", "control": "ctrl", "option": "alt"}
        mod = mod_map.get(m_combo.group(1).lower(), m_combo.group(1).lower())
        key = m_combo.group(2).lower()
        return InstantIntent(
            kind="press_hotkey",
            commands=[f"hotkey {mod}+{key}"],
            summary=f"Pressed {mod.upper()}+{key.upper()}",
        )

    # Open YouTube and search directly: "open youtube and search python" / "play lofi on youtube"
    m_yt_open = re.match(
        r"^(?:(?:open|launch)\s+youtube\s+(?:and\s+)?(?:search(?:\s+for)?|play)\s+(.+)|(?:youtube\s+search(?:\s+for)?|play)\s+(.+?)(?:\s+on\s+youtube)?)$",
        cleaned,
        re.I,
    )
    if m_yt_open and ("youtube" in cleaned.lower()):
        yt_q = (m_yt_open.group(1) or m_yt_open.group(2) or "").strip()
        if yt_q:
            yt_url = f"https://www.youtube.com/results?search_query={quote_plus(yt_q)}"
            return InstantIntent(
                kind="open_youtube_search",
                commands=[
                    f'open_url "{yt_url}" "Google Chrome"',
                    f'say "Searching YouTube for {yt_q}."',
                ],
                summary=f"Searching YouTube for {yt_q}.",
            )

    # Open folder, desktop app via Dock/Spotlight (PRIORITY 1!), or explicit web URL (FALLBACK ONLY!)
    m_open = _OPEN_APP_RE.match(cleaned)
    if m_open:
        raw_target = m_open.group(1).strip()
        low = raw_target.lower()
        # 1. Well-known folders
        if low in FOLDER_ALIASES:
            path = FOLDER_ALIASES[low]
            return InstantIntent(
                kind="open_folder",
                commands=[f'open_path "{path}"', f'say "Opened {raw_target}."'],
                summary=f"Opened {raw_target}.",
            )
        # 2. Explicit web URLs (with a dot like github.com) or explicit "<name> web"
        if low.endswith(" web") or ("." in raw_target and " " not in raw_target and low not in APP_ALIASES):
            url = _build_url_for_query(raw_target, force_search=False)
            return InstantIntent(
                kind="open_site",
                commands=[f'open_url "{url}" "Google Chrome"', f'say "Opening {raw_target} in Chrome."'],
                summary=f"Opening {raw_target} in Chrome.",
            )
        # 3. Always try native macOS Dock -> Spotlight -> Installed App first!
        # If not installed on the Mac, AeroState's performHumanAppLaunch automatically falls back to Chrome.
        app_name = resolve_app_name(raw_target)
        return InstantIntent(
            kind="open_app",
            commands=[f'focus_app "{app_name}"'],
            summary=f"Opening {app_name}.",
        )

    # Smart click by UI element label: "click compose", "click the send button", "tap sign in"
    m_click_lbl = _CLICK_LABEL_RE.match(cleaned)
    if m_click_lbl:
        target_lbl = m_click_lbl.group(1).strip().strip('"').strip("'")
        if target_lbl and target_lbl.lower() not in ("here", "this", "there"):
            return InstantIntent(
                kind="click_element",
                commands=[f'click_element "{target_lbl}"'],
                summary=f"Clicking {target_lbl}",
            )

    return None
