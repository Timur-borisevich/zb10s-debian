import sys
# ZB10S: видео по DLNA/Cast-ссылке (uridecodebin).  Телефоны снимают 4K HDR
# HEVC 10 бит: mppvideodec выдаёт NV12_10LE40, videoconvert переводит его
# неверно (зелёный экран) и медленно.  Просим mppvideodec выдать NV12 и
# уменьшить кадр аппаратно (RGA) до 1920x1080 с сохранением пропорций.
p = sys.argv[1] + "/src/pipeline/MediaPipeline.cpp"; s = open(p).read()
if "ZB10S urinv12" in s: print("уже"); sys.exit()
helper = '''
// ZB10S urinv12: настройка mppvideodec внутри uridecodebin
static GstPadProbeReturn zbMppCapsProbe(GstPad* pad, GstPadProbeInfo* info, gpointer dec) {
    GstEvent* ev = GST_PAD_PROBE_INFO_EVENT(info);
    if (GST_EVENT_TYPE(ev) != GST_EVENT_CAPS) return GST_PAD_PROBE_OK;
    GstCaps* caps = nullptr; gst_event_parse_caps(ev, &caps);
    gint w = 0, h = 0;
    if (caps) {
        const GstStructure* st = gst_caps_get_structure(caps, 0);
        gst_structure_get_int(st, "width", &w); gst_structure_get_int(st, "height", &h);
    }
    if (w > 0 && h > 0) {
        const double k = std::min(1.0, std::min(1920.0 / w, 1080.0 / h));
        const guint nw = (guint)(w * k) & ~1u, nh = (guint)(h * k) & ~1u;
        if (k < 1.0) g_object_set(G_OBJECT(dec), "width", nw, "height", nh, nullptr);
        g_message("ZB10S: mppvideodec %dx%d -> %ux%u NV12", w, h, k < 1.0 ? nw : (guint)w, k < 1.0 ? nh : (guint)h);
    }
    (void)pad;
    return GST_PAD_PROBE_REMOVE;
}
static void zbOnDeepElementAdded(GstBin*, GstBin*, GstElement* el, gpointer) {
    GstElementFactory* f = gst_element_get_factory(el);
    if (!f || g_strcmp0(GST_OBJECT_NAME(f), "mppvideodec") != 0) return;
    g_object_set(G_OBJECT(el), "format", 23 /* NV12 */, nullptr);
    if (GstPad* sp = gst_element_get_static_pad(el, "sink")) {
        gst_pad_add_probe(sp, GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM, zbMppCapsProbe, el, nullptr);
        gst_object_unref(sp);
    }
}

'''
anchor = "GstElement* MediaPipeline::createVideoSink(const char* name, bool realtime)\n{"
assert s.count(anchor) == 1
s = s.replace(anchor, helper + anchor)
o = '''    GstElement* uridecodebin  = gst_element_factory_make("uridecodebin",   "urisrc");
'''
assert s.count(o) == 1
s = s.replace(o, o + '''    if (uridecodebin) g_signal_connect(uridecodebin, "deep-element-added", G_CALLBACK(zbOnDeepElementAdded), nullptr);
''')
if "#include <algorithm>" not in s: s = "#include <algorithm>\n" + s
open(p, "w").write(s); print("ok")
