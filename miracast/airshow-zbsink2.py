import sys
# ZB10S: waylandsink должен выбираться раньше проверки «нет окна Qt -> fakesink»:
# при --hidden сцена Qt не создаётся, m_videoFrameCallback пустой, и видео
# уходило в fakesink (кадры декодировались, но не показывались).
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
head = '''GstElement* MediaPipeline::createVideoSink(const char* name, bool realtime)
{
'''
i = s.index(head) + len(head)
a = s.index("    // ZB10S: AIRSHOW_WAYLANDSINK=1", i)
b = s.index('        g_warning("AIRSHOW_WAYLANDSINK: waylandsink недоступен, вывод через Qt");\n    }\n', a)
b += len('        g_warning("AIRSHOW_WAYLANDSINK: waylandsink недоступен, вывод через Qt");\n    }\n')
block = s[a:b]
if s.index("if (!m_videoFrameCallback)", i) < a:
    s = s[:a] + s[b:]
    s = s[:i] + block + "\n" + s[i:]
    open(p, "w").write(s); print("ok: waylandsink перенесён выше")
else:
    print("уже")
