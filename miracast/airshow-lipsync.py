import sys
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
if "ZB10S lipsync" in s: print("уже"); sys.exit()
o = '''            g_object_set(wl, "fullscreen", TRUE, nullptr);
            if (realtime)
                g_object_set(wl, "sync", FALSE, "async", FALSE, nullptr);'''
assert s.count(o) == 1
s = s.replace(o, '''            g_object_set(wl, "fullscreen", TRUE, nullptr);
            // ZB10S lipsync: у Miracast есть звук, и autoaudiosink играет его по
            // часам конвейера (буфер 100 мс + буфер звуковой карты).  Без sync
            // видео показывалось сразу и обгоняло звук.  Для Miracast видео
            // тоже по часам: тогда звук и картинка совпадают.
            const bool lipsync = g_str_has_prefix(name, "mir-");
            if (realtime)
                g_object_set(wl, "sync", lipsync ? TRUE : FALSE, "async", FALSE, nullptr);
            if (lipsync)
                g_object_set(wl, "max-lateness", (gint64)(40 * GST_MSECOND), "qos", TRUE, nullptr);''')
open(p, "w").write(s); print("ok")
