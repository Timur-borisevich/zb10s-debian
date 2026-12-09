import sys
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
if "AIRSHOW_WAYLANDSINK" in s: print("уже"); sys.exit()
def rep(o, n):
    global s; assert s.count(o) == 1, o; s = s.replace(o, n)
rep('''    GstElement* sink = gst_element_factory_make("appsink", name);
    if (!sink) return nullptr;
''', '''    // ZB10S: AIRSHOW_WAYLANDSINK=1 - видео прямо в Wayland, как у uxplay на
    // планшете: кадры mppvideodec (NV12) идут в waylandsink без перевода в
    // RGBA на процессоре и без копии в окно Qt.  Окно Qt остаётся экраном
    // ожидания; видео - отдельное полноэкранное окно.
    if (std::getenv("AIRSHOW_WAYLANDSINK")) {
        GstElement* wl = gst_element_factory_make("waylandsink", name);
        if (wl) {
            g_object_set(wl, "fullscreen", TRUE, nullptr);
            if (realtime)
                g_object_set(wl, "sync", FALSE, "async", FALSE, nullptr);
            return wl;
        }
        g_warning("AIRSHOW_WAYLANDSINK: waylandsink недоступен, вывод через Qt");
    }

    GstElement* sink = gst_element_factory_make("appsink", name);
    if (!sink) return nullptr;
''')
# Аппаратный декодер Rockchip (MPP) первым, до VA-API и программного avdec_h264.
rep('''    GstElement* videoDecode = gst_element_factory_make("vaapih264dec", "videodecode");''',
    '''    GstElement* videoDecode = gst_element_factory_make("mppvideodec", "videodecode");  // ZB10S: Rockchip MPP
    if (!videoDecode) videoDecode = gst_element_factory_make("vaapih264dec", "videodecode");''')
rep('''    GstElement* videoDecode = gst_element_factory_make("vaapidecodebin", "mir-videodecode");''',
    '''    GstElement* videoDecode = gst_element_factory_make("mppvideodec", "mir-videodecode");  // ZB10S: Rockchip MPP
    if (!videoDecode) videoDecode = gst_element_factory_make("vaapidecodebin", "mir-videodecode");''')
if "#include <cstdlib>" not in s:
    s = s.replace('#include <gst/app/gstappsink.h>\n', '#include <gst/app/gstappsink.h>\n#include <cstdlib>\n', 1)
open(p, "w").write(s); print("ok")
