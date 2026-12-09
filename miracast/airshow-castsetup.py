import sys
# ZB10S: Android (Cast SDK: YouTube, «Трансляция») при обнаружении спрашивает
# у приёмника сведения об устройстве в пространстве имён
# urn:x-cast:com.google.cast.setup (запрос eureka_info).  AirShow его
# игнорировал, телефон через 5 с отключался и не показывал устройство.
# Отвечаем eureka_info с именем и версией; всё, что приходит, пишем в журнал.
p = sys.argv[1] + "/src/cast/CastSession.cpp"; s = open(p).read()
if "ZB10S castsetup" in s: print("уже"); sys.exit()
o = '''    } else {
        qWarning("CastSession: unknown namespace '%s' — ignoring", ns.c_str());
    }'''
assert s.count(o) == 1
s = s.replace(o, '''    } else if (ns == "urn:x-cast:com.google.cast.setup") {  // ZB10S castsetup
        const std::string body = msg.payload_type() == CastMessage::STRING ? msg.payload_utf8() : std::string("<binary>");
        qWarning("CastSession: setup <- %s", body.c_str());
        QJsonObject req = QJsonDocument::fromJson(QByteArray::fromStdString(body)).object();
        const QString type = req.value(QStringLiteral("type")).toString();
        QJsonObject data{
            {QStringLiteral("version"), 8},
            {QStringLiteral("name"), QStringLiteral("ZB10S")},
            {QStringLiteral("build_info"), QJsonObject{{QStringLiteral("cast_build_revision"), QStringLiteral("1.56.500000")},
                                                       {QStringLiteral("system_build_number"), QStringLiteral("500000")}}},
            {QStringLiteral("device_info"), QJsonObject{{QStringLiteral("manufacturer"), QStringLiteral("ZB10S")},
                                                        {QStringLiteral("product_name"), QStringLiteral("ZB10S")},
                                                        {QStringLiteral("model_name"), QStringLiteral("AirShow")}}},
            {QStringLiteral("net"), QJsonObject{{QStringLiteral("online"), true}}},
            {QStringLiteral("setup_state"), 60},
        };
        QJsonObject resp{
            {QStringLiteral("type"), type.isEmpty() ? QStringLiteral("eureka_info") : type},
            {QStringLiteral("request_id"), req.value(QStringLiteral("request_id"))},
            {QStringLiteral("response_code"), 200},
            {QStringLiteral("response_string"), QStringLiteral("OK")},
            {QStringLiteral("data"), data},
        };
        const QByteArray out = QJsonDocument(resp).toJson(QJsonDocument::Compact);
        qWarning("CastSession: setup -> %s", out.constData());
        sendMessage(makeJsonMsg(QString::fromStdString(msg.destination_id()),
                                QString::fromStdString(msg.source_id()),
                                QStringLiteral("urn:x-cast:com.google.cast.setup"), out));
    } else {
        qWarning("CastSession: unknown namespace '%s' — ignoring", ns.c_str());
    }''')
open(p, "w").write(s); print("ok")
