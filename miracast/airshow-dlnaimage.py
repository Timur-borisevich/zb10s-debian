import sys
# ZB10S: фото по DLNA.  AirShow объявлял только видео и звук, и пульты не
# предлагали отправить картинку.  Объявляем image/jpeg, png, gif, webp, heic;
# картинку показываем отдельным конвейером: декодер -> вписать в 1280x800 с
# полями -> imagefreeze (держит кадр) -> waylandsink на весь экран.
p = sys.argv[1] + "/src/protocol/DlnaHandler.cpp"; s = open(p).read()
if "ZB10S dlnaimage" in s: print("уже"); sys.exit()
def rep(o, n):
    global s; assert s.count(o) == 1, o; s = s.replace(o, n)
rep('''        "http-get:*:video/3gpp:*";''', '''        "http-get:*:video/3gpp:*,"
        "http-get:*:image/jpeg:*,"
        "http-get:*:image/png:*,"
        "http-get:*:image/gif:*,"
        "http-get:*:image/webp:*,"
        "http-get:*:image/heic:*";''')
rep('''// ── DlnaHandler ───────────────────────────────────────────────────────────────''', '''// ZB10S dlnaimage: показ картинок
static GstElement* g_zbImagePipe = nullptr;
static void zbStopImage() {
    if (!g_zbImagePipe) return;
    gst_element_set_state(g_zbImagePipe, GST_STATE_NULL);
    gst_object_unref(g_zbImagePipe);
    g_zbImagePipe = nullptr;
}
static bool zbIsImage(const std::string& uri, const std::string& meta) {
    if (meta.find("object.item.imageItem") != std::string::npos) return true;
    if (meta.find(":image/") != std::string::npos) return true;
    std::string u = uri.substr(0, uri.find('?'));
    std::transform(u.begin(), u.end(), u.begin(), ::tolower);
    for (const char* e : {".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic", ".bmp"})
        if (u.size() > strlen(e) && u.compare(u.size() - strlen(e), strlen(e), e) == 0) return true;
    return false;
}
static void zbShowImage(const std::string& uri) {
    zbStopImage();
    gchar* esc = g_strescape(uri.c_str(), nullptr);
    gchar* desc = g_strdup_printf(
        "uridecodebin uri=\\"%s\\" ! videoconvert ! videoscale add-borders=true ! "
        "video/x-raw,width=1280,height=800,pixel-aspect-ratio=1/1 ! imagefreeze ! "
        "videoconvert ! waylandsink name=img-videosink fullscreen=true sync=false", esc);
    GError* err = nullptr;
    g_zbImagePipe = gst_parse_launch(desc, &err);
    if (err) { g_warning("DLNA image: %s", err->message); g_error_free(err); }
    if (g_zbImagePipe) gst_element_set_state(g_zbImagePipe, GST_STATE_PLAYING);
    g_message("DLNA image: %s", uri.c_str());
    g_free(desc); g_free(esc);
}

// ── DlnaHandler ───────────────────────────────────────────────────────────────''')
rep('''    // ZB10S dlnaresp: пустой адрес - только сбросить, не запускать
    if (uri.empty()) {''', '''    // ZB10S dlnaimage: картинка - свой конвейер, видео - как раньше
    const bool isImage = zbIsImage(uri, metadata);
    QMetaObject::invokeMethod(this, [this, uri, isImage]() {
        zbStopImage();
        if (isImage) {
            if (m_pipeline) m_pipeline->stopUri();
            zbShowImage(uri);
            if (m_connectionBridge) m_connectionBridge->setConnected(true, "DLNA Controller", "DLNA");
        }
    }, Qt::QueuedConnection);
    if (isImage) {
    } else
    // ZB10S dlnaresp: пустой адрес - только сбросить, не запускать
    if (uri.empty()) {''')
rep('''    QMetaObject::invokeMethod(this, [this]() {
        if (m_pipeline) {
            m_pipeline->stopUri();
        }
        if (m_connectionBridge) {
            m_connectionBridge->setConnected(false);''', '''    QMetaObject::invokeMethod(this, [this]() {
        zbStopImage();  // ZB10S dlnaimage
        if (m_pipeline) {
            m_pipeline->stopUri();
        }
        if (m_connectionBridge) {
            m_connectionBridge->setConnected(false);''')
open(p, "w").write(s); print("ok")
