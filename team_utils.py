"""Shared team-name and flag helpers for the SportStatsAPI importer."""

NAMES = {
    "albania": "אלבניה",
    "andorra": "אנדורה",
    "armenia": "ארמניה",
    "austria": "אוסטריה",
    "azerbaijan": "אזרבייג'ן",
    "belarus": "בלארוס",
    "belgium": "בלגיה",
    "bosnia and herzegovina": "בוסניה והרצגובינה",
    "bulgaria": "בולגריה",
    "croatia": "קרואטיה",
    "cyprus": "קפריסין",
    "czech republic": "צ'כיה",
    "czechia": "צ'כיה",
    "denmark": "דנמרק",
    "england": "אנגליה",
    "estonia": "אסטוניה",
    "faroe islands": "איי פארו",
    "finland": "פינלנד",
    "france": "צרפת",
    "georgia": "גאורגיה",
    "germany": "גרמניה",
    "gibraltar": "גיברלטר",
    "greece": "יוון",
    "hungary": "הונגריה",
    "iceland": "איסלנד",
    "israel": "ישראל",
    "italy": "איטליה",
    "kazakhstan": "קזחסטן",
    "kosovo": "קוסובו",
    "latvia": "לטביה",
    "liechtenstein": "ליכטנשטיין",
    "lithuania": "ליטא",
    "luxembourg": "לוקסמבורג",
    "malta": "מלטה",
    "moldova": "מולדובה",
    "montenegro": "מונטנגרו",
    "netherlands": "הולנד",
    "holland": "הולנד",
    "north macedonia": "מקדוניה הצפונית",
    "macedonia": "מקדוניה הצפונית",
    "northern ireland": "צפון אירלנד",
    "norway": "נורווגיה",
    "poland": "פולין",
    "portugal": "פורטוגל",
    "republic of ireland": "אירלנד",
    "ireland": "אירלנד",
    "romania": "רומניה",
    "russia": "רוסיה",
    "san marino": "סן מרינו",
    "scotland": "סקוטלנד",
    "serbia": "סרביה",
    "slovakia": "סלובקיה",
    "slovenia": "סלובניה",
    "spain": "ספרד",
    "sweden": "שבדיה",
    "switzerland": "שווייץ",
    "turkey": "טורקיה",
    "turkiye": "טורקיה",
    "ukraine": "אוקראינה",
    "wales": "ויילס",
}

FLAGS = {
    "albania": "al",
    "andorra": "ad",
    "armenia": "am",
    "austria": "at",
    "azerbaijan": "az",
    "belarus": "by",
    "belgium": "be",
    "bosnia and herzegovina": "ba",
    "bulgaria": "bg",
    "croatia": "hr",
    "cyprus": "cy",
    "czech republic": "cz",
    "czechia": "cz",
    "denmark": "dk",
    "england": "gb-eng",
    "estonia": "ee",
    "faroe islands": "fo",
    "finland": "fi",
    "france": "fr",
    "georgia": "ge",
    "germany": "de",
    "gibraltar": "gi",
    "greece": "gr",
    "hungary": "hu",
    "iceland": "is",
    "israel": "il",
    "italy": "it",
    "kazakhstan": "kz",
    "kosovo": "xk",
    "latvia": "lv",
    "liechtenstein": "li",
    "lithuania": "lt",
    "luxembourg": "lu",
    "malta": "mt",
    "moldova": "md",
    "montenegro": "me",
    "netherlands": "nl",
    "holland": "nl",
    "north macedonia": "mk",
    "macedonia": "mk",
    "northern ireland": "gb-nir",
    "norway": "no",
    "poland": "pl",
    "portugal": "pt",
    "republic of ireland": "ie",
    "ireland": "ie",
    "romania": "ro",
    "russia": "ru",
    "san marino": "sm",
    "scotland": "gb-sct",
    "serbia": "rs",
    "slovakia": "sk",
    "slovenia": "si",
    "spain": "es",
    "sweden": "se",
    "switzerland": "ch",
    "turkey": "tr",
    "turkiye": "tr",
    "ukraine": "ua",
    "wales": "gb-wls",
}


def normalize(name: str) -> str:
    text = (name or "").strip().lower().replace("&", " and ").replace(".", "")
    text = text.replace("ü", "u").replace("'", "")
    return " ".join(text.split())


def hebrew_name(name: str) -> str:
    return NAMES.get(normalize(name), name)


def flag_url(name: str, logo: str | None) -> str:
    code = FLAGS.get(normalize(name))
    if code:
        return f"https://flagcdn.com/w80/{code}.png"
    if logo and logo.startswith("https://"):
        return logo
    return "https://flagcdn.com/w80/un.png"


# Stable SportStatsAPI team codes are preferred over provider display names.
# These values were verified against the live games table and current crest map.
PROVIDER_TEAMS = {
    "tak": ("א.א.ק. אתונה", "https://a.espncdn.com/i/teamlogos/soccer/500/887.png"),
    "tow": ("רומא", "https://a.espncdn.com/i/teamlogos/soccer/500/104.png"),
    "t33": ("באיירן מינכן", "https://a.espncdn.com/i/teamlogos/soccer/500/132.png"),
    "tbc7": ("קלאב ברוז׳", "https://a.espncdn.com/i/teamlogos/soccer/500/570.png"),
    "t23r": ("דפורטיבו לה קורוניה", "https://scdn.ovixia.app/images/scn1tr4b/production/cd0e5ce07f9273bd8276e3bb269addaff65037c9-1080x1080.svg"),
    "t15g": ("פיינורד", "https://a.espncdn.com/i/teamlogos/soccer/500/142.png"),
    "t2hk": ("גלאטסראיי", "https://a.espncdn.com/i/teamlogos/soccer/500/432.png"),
    "tki": ("הפועל באר שבע", "https://assets.footylogos.com/logos/hapoel-beer-sheva/hapoel-beer-sheva-logo-footylogos.svg"),
    "to3": ("נאפולי", "https://a.espncdn.com/i/teamlogos/soccer/500/114.png"),
    "tl4": ("מכבי נתניה", "https://assets.footylogos.com/logos/maccabi-netanya/maccabi-netanya-logo-footylogos.svg"),
    "tp": ("פריז סן ז׳רמן", "https://a.espncdn.com/i/teamlogos/soccer/500/160.png"),
    "t7g": ("ר.ב. לייפציג", "https://a.espncdn.com/i/teamlogos/soccer/500/11420.png"),
    "t5gx": ("סבאח באקו", "https://a.espncdn.com/i/teamlogos/soccer/500/21922.png"),
    "tc15": ("סלביה פראג", "https://a.espncdn.com/i/teamlogos/soccer/500/494.png"),
    "t1l1": ("ספורטינג ליסבון", "https://a.espncdn.com/i/teamlogos/soccer/500/2250.png"),
    "t1cp": ("ויקינג", "https://a.espncdn.com/i/teamlogos/soccer/500/510.png"),
    "tkc": ("בני סכנין", "https://assets.footylogos.com/logos/ihud-bnei-sakhnin/ihud-bnei-sakhnin-logo-footylogos.svg"),
}

def provider_team_display(name: str, provider_code: str | None = None) -> str:
    mapped = PROVIDER_TEAMS.get(str(provider_code or "").strip().lower())
    return mapped[0] if mapped else hebrew_name(name)

def provider_team_logo(provider_code: str | None) -> str | None:
    mapped = PROVIDER_TEAMS.get(str(provider_code or "").strip().lower())
    return mapped[1] if mapped else None

