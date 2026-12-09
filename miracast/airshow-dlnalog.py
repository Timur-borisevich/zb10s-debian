import sys
# ZB10S: журнал DLNA-действий (какое действие и какой адрес пришли).
p = sys.argv[1] + "/src/protocol/DlnaHandler.cpp"; s = open(p).read()
if "ZB10S dlnalog" in s: print("уже"); sys.exit()
o = '''    if (strcmp(actionName, "SetAVTransportURI") == 0) {'''
assert s.count(o) == 1
s = s.replace(o, '''    qWarning("DLNA: action %s", actionName);  // ZB10S dlnalog
''' + o)
o = '''    std::string metadata = getArgValue(actionDoc, "CurrentURIMetaData");
'''
assert s.count(o) == 1
s = s.replace(o, o + '''    qWarning("DLNA: CurrentURI='%s'", uri.c_str());
    if (uri.empty() && actionDoc) {
        DOMString raw = ixmlPrintDocument(actionDoc);
        if (raw) { qWarning("DLNA: action XML: %.1500s", raw); ixmlFreeDOMString(raw); }
    }
''')
open(p, "w").write(s); print("ok")
