import sys
# ZB10S: задержка Miracast.  tsdemux по умолчанию добавляет 700 мс «для
# плавного разбора», rtpjitterbuffer у AirShow - 100 мс.  Вместе с буфером
# звука и синхронизацией по часам выходило около 2 с.  Снижаем: tsdemux
# 100 мс, jitterbuffer 60 мс; можно подстроить переменными окружения
# AIRSHOW_TS_LATENCY / AIRSHOW_JITTER_MS без пересборки.
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
if "AIRSHOW_TS_LATENCY" in s: print("уже"); sys.exit()
o = '''    g_object_set(jitterbuf, "latency", 100, nullptr);  // ms'''
assert s.count(o) == 1
s = s.replace(o, '''    {   // ZB10S: меньше задержка (см. airshow-latency.py)
        const char* j = std::getenv("AIRSHOW_JITTER_MS");
        const char* t = std::getenv("AIRSHOW_TS_LATENCY");
        g_object_set(jitterbuf, "latency", j ? (guint)atoi(j) : 60u, nullptr);  // ms
        g_object_set(tsdemux, "latency", t ? atoi(t) : 100, nullptr);          // ms
    }''')
open(p, "w").write(s); print("ok")
