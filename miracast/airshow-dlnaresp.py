import sys, re
# ZB10S: libupnp сам дописывает «Response» к имени действия в
# UpnpAddToActionResponse(), а AirShow передавал уже «XxxResponse» - в ответах
# выходило <u:SetAVTransportURIResponseResponse>, и BubbleUPnP и другие
# пульты считали команды неудавшимися.  Плюс: пустой SetAVTransportURI
# (так пульты сбрасывают очередь) не должен запускать воспроизведение.
p = sys.argv[1] + "/src/protocol/DlnaHandler.cpp"; s = open(p).read()
if "ZB10S dlnaresp" in s: print("уже"); sys.exit()
s, n = re.subn(r'UpnpAddToActionResponse\(doc, "(\w+?)Response",', r'UpnpAddToActionResponse(doc, "\1",', s)
o = '''    QMetaObject::invokeMethod(this, [this, uri]() {
        // A fresh pipeline per URI: Cast shares it and may have configured it.'''
assert s.count(o) == 1
s = s.replace(o, '''    // ZB10S dlnaresp: пустой адрес - только сбросить, не запускать
    if (uri.empty()) {
        QMetaObject::invokeMethod(this, [this]() { if (m_pipeline) m_pipeline->stopUri(); }, Qt::QueuedConnection);
    } else
''' + o)
open(p, "w").write(s); print("ok: ответов исправлено", n)
