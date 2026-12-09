import sys
root = sys.argv[1] + "/src/protocol/"
def patch(rel, pairs):
    p = root + rel; s = open(p).read()
    if "m_p2pServer" in s: print("уже", rel); return
    for o, n in pairs:
        assert s.count(o) == 1, (rel, o); s = s.replace(o, n)
    open(p, "w").write(s); print("ok", rel)

patch("MiracastHandler.h", [
    ("    void onMiceConnection();\n",
     "    void onMiceConnection();\n"
     "    // ZB10S: Miracast через Wi-Fi Direct (Android).  Служба zb-miracast-p2p\n"
     "    // собирает P2P-группу с телефоном и сообщает адрес источника сюда:\n"
     "    // 127.0.0.1:7252, строка \"P2P <ip> <rtsp-port> <имя>\".  Дальше - тот же\n"
     "    // RTSP-обмен M1-M7, что и для MS-MICE.  Конец сессии -> \"END\" в ответ.\n"
     "    void onP2pControl();\n"),
    ("    QTcpSocket*       m_rtspSocket     = nullptr;\n",
     "    QTcpSocket*       m_rtspSocket     = nullptr;\n"
     "    QTcpServer*       m_p2pServer      = nullptr;  // ZB10S: 127.0.0.1:7252\n"
     "    QTcpSocket*       m_p2pCtl         = nullptr;  // ZB10S: текущая P2P-сессия\n"),
])

patch("MiracastHandler.cpp", [
    ("""    m_running = true;
    m_state   = State::WaitingSourceReady;
    qDebug("Miracast: listening on port %u (MS-MICE)", static_cast<unsigned>(kMicePort));
""", """    m_running = true;
    m_state   = State::WaitingSourceReady;
    qDebug("Miracast: listening on port %u (MS-MICE)", static_cast<unsigned>(kMicePort));

    // ZB10S: вход для Miracast через Wi-Fi Direct (только localhost)
    m_p2pServer = new QTcpServer(this);
    connect(m_p2pServer, &QTcpServer::newConnection, this, &MiracastHandler::onP2pControl);
    if (!m_p2pServer->listen(QHostAddress::LocalHost, 7252)) {
        qWarning("Miracast: P2P control port 7252: %s", qPrintable(m_p2pServer->errorString()));
    }
"""),
    ("""void MiracastHandler::onMiceConnection() {""", """void MiracastHandler::onP2pControl() {
    QTcpSocket* c = m_p2pServer ? m_p2pServer->nextPendingConnection() : nullptr;
    if (!c) return;
    connect(c, &QTcpSocket::readyRead, this, [this, c] {
        if (!c->canReadLine()) return;
        const QStringList f = QString::fromUtf8(c->readLine()).trimmed().split(' ');
        if (f.size() < 3 || f[0] != QStringLiteral("P2P")) {
            c->write("ERR\\n"); c->disconnectFromHost(); return;
        }
        const bool sessionActive = m_state != State::Idle && m_state != State::WaitingSourceReady;
        if (sessionActive) {
            c->write("BUSY\\n"); c->disconnectFromHost(); return;
        }
        QHostAddress addr(f[1]);
        bool ok = false;
        const uint port = f[2].toUInt(&ok);
        if (addr.isNull() || !ok || port == 0 || port > 65535) {
            c->write("ERR\\n"); c->disconnectFromHost(); return;
        }
        if (m_p2pCtl && m_p2pCtl != c) m_p2pCtl->disconnectFromHost();
        m_p2pCtl     = c;
        m_sourceAddr = addr;
        m_rtspPort   = static_cast<uint16_t>(port);
        m_sourceName = f.size() > 3 ? f.mid(3).join(' ') : QStringLiteral("Android");
        qDebug("Miracast: P2P source %s:%u '%s'", qPrintable(f[1]), port, qPrintable(m_sourceName));
        c->write("OK\\n");
        connectToSource();
    });
    connect(c, &QTcpSocket::disconnected, this, [this, c] {
        if (m_p2pCtl == c) m_p2pCtl = nullptr;
        c->deleteLater();
    });
}

void MiracastHandler::onMiceConnection() {"""),
    ("""    if (m_miceClient) {
        closeGracefully(m_miceClient, this);
    }

    m_rtspBuffer.clear();
    m_miceBuffer.clear();""", """    if (m_miceClient) {
        closeGracefully(m_miceClient, this);
    }

    if (m_p2pCtl) {  // ZB10S: сообщить службе Wi-Fi Direct, что сессия кончилась
        m_p2pCtl->write("END\\n");
        m_p2pCtl->flush();
        m_p2pCtl->disconnectFromHost();
        m_p2pCtl = nullptr;
    }

    m_rtspBuffer.clear();
    m_miceBuffer.clear();"""),
])
