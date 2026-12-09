import sys
root = sys.argv[1]
def patch(rel, pairs):
    p = f"{root}/{rel}"; s = open(p).read()
    for o, n in pairs:
        if n in s: continue
        assert s.count(o) == 1, (rel, o); s = s.replace(o, n)
    open(p, "w").write(s); print("ok", rel)
# ZB10S: --hidden - без окна Qt (экран ожидания не нужен: видео идёт в
# waylandsink, AirPlay - у uxplay).  visibility: FullScreen сам показывает
# окно, поэтому при --hidden ставим Window.Hidden.  Подтверждения
# подключений выключены в настройках (security/requireApproval=false).
patch("qml/main.qml", [
    ('''    visible: true''', '''    visible: Qt.application.arguments.indexOf("--hidden") === -1'''),
    ('''    visibility: Qt.application.arguments.indexOf("--windowed") !== -1''',
     '''    visibility: Qt.application.arguments.indexOf("--hidden") !== -1 ? Window.Hidden
              : Qt.application.arguments.indexOf("--windowed") !== -1'''),
])
patch("src/main.cpp", [('''    parser.addOption({QStringLiteral("windowed"),''', '''    parser.addOption({QStringLiteral("hidden"),
                      QStringLiteral("ZB10S: no Qt window (video goes to waylandsink).")});
    parser.addOption({QStringLiteral("windowed"),''')])
