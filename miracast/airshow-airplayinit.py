import sys
# ZB10S: конвейер AirPlay (appsrc) создавался только после
# sceneGraphInitialized окна Qt.  При --hidden окно не показывается, сигнала
# нет, и кадры AirPlay некуда было отдавать.  С AIRSHOW_WAYLANDSINK видео
# идёт в waylandsink, окно Qt не нужно - создаём конвейер сразу.
p = sys.argv[1] + "/src/ui/ReceiverWindow.cpp"; s = open(p).read()
if "ZB10S airplayinit" in s: print("уже"); sys.exit()
o = '''    if (window) {
        QObject::connect(window, &QQuickWindow::sceneGraphInitialized,'''
assert s.count(o) == 1
s = s.replace(o, '''    if (window && std::getenv("AIRSHOW_WAYLANDSINK") && !std::getenv("AIRSHOW_NO_AIRPLAY")) {  // ZB10S airplayinit
        m_pipelineInitialized = true;
        if (!m_pipeline.initAppsrcPipeline(nullptr))
            qWarning("ReceiverWindow — initAppsrcPipeline(waylandsink) failed");
    }
''' + o)
if "#include <cstdlib>" not in s: s = "#include <cstdlib>\n" + s
open(p, "w").write(s); print("ok")
