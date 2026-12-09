import sys
root = sys.argv[1]
def patch(rel, pairs):
    p = f"{root}/{rel}"; s = open(p).read()
    if "AIRSHOW_NO_AIRPLAY" in s: print("уже", rel); return
    for o, n in pairs:
        assert s.count(o) == 1, (rel, o); s = s.replace(o, n)
    open(p, "w").write(s); print("ok", rel)
# ZB10S: AirPlay на планшете принимает uxplay (HiDPI, Wi-Fi-режим, сторож),
# поэтому в AirShow он выключается переменной AIRSHOW_NO_AIRPLAY=1.
patch("src/discovery/DiscoveryManager.cpp", [
    ('#include "discovery/DiscoveryManager.h"\n', '#include "discovery/DiscoveryManager.h"\n#include <cstdlib>\n'),
    ('    // --- _airplay._tcp (DISC-01) ---\n', '    const bool noAirPlay = std::getenv("AIRSHOW_NO_AIRPLAY") != nullptr;\n    // --- _airplay._tcp (DISC-01) ---\n'),
    ('    m_advertiser->advertise("_airplay._tcp", name, kAirPlayPort, airplayTxt);', '    if (!noAirPlay) m_advertiser->advertise("_airplay._tcp", name, kAirPlayPort, airplayTxt);'),
    ('    m_advertiser->advertise("_raop._tcp", raopName, kAirPlayPort, raopTxt);', '    if (!noAirPlay) m_advertiser->advertise("_raop._tcp", raopName, kAirPlayPort, raopTxt);'),
])
patch("src/main.cpp", [
    ('    // AirPlay handler (Phase 4)\n    {\n', '    // AirPlay handler (Phase 4); ZB10S: AIRSHOW_NO_AIRPLAY=1 - AirPlay принимает uxplay\n    if (!std::getenv("AIRSHOW_NO_AIRPLAY")) {\n'),
    ('#include "protocol/AirPlayHandler.h"\n', '#include "protocol/AirPlayHandler.h"\n#include <cstdlib>\n'),
])
