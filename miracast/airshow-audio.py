import sys, re
# ZB10S: звук, как и видео, выбирался по «есть ли окно Qt» (m_videoFrameCallback).
# При --hidden окна нет, и звук уходил в fakesink.  С AIRSHOW_WAYLANDSINK
# считаем, что экран и звук есть.
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
if "zbHasOutput()" in s: print("уже"); sys.exit()
n = len(re.findall(r"m_videoFrameCallback\s*\n?\s*\?\s*makeAudioSink", s))
s = re.sub(r"m_videoFrameCallback(\s*\n?\s*\?\s*makeAudioSink)", r"zbHasOutput()\1", s)
s = s.replace("bool audioOutputUsable() {", "bool audioOutputUsable();\n", 1) if False else s
# zbHasOutput - метод-заменитель: окно Qt или вывод в Wayland
s = s.replace("GstElement* MediaPipeline::createVideoSink(const char* name, bool realtime)\n{",
 "GstElement* MediaPipeline::createVideoSink(const char* name, bool realtime)\n{", 1)
s = s.replace("#include <cstdlib>\n", "#include <cstdlib>\n#define zbHasOutput() (m_videoFrameCallback || std::getenv(\"AIRSHOW_WAYLANDSINK\"))\n", 1)
open(p, "w").write(s); print("ok: заменено", n)
