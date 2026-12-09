import sys
# ZB10S: AirShow раздавал урезанные описания служб DLNA (SCPD) из строк в
# коде - действия без аргументов.  Пульты (BubbleUPnP) шлют только
# объявленные аргументы, поэтому SetAVTransportURI приходил пустым (без
# адреса видео).  Берём полные resources/dlna/*-scpd.xml рядом с
# MediaRenderer.xml, а строки из кода - только если файла нет.
p = sys.argv[1] + "/src/discovery/UpnpAdvertiser.cpp"; s = open(p).read()
if "ZB10S scpd" in s: print("уже"); sys.exit()
o = '''    for (auto& f : files) {
        std::string path = tmpDir + "/" + f.name;
        std::ofstream out(path);
        if (out.is_open()) {
            out << f.content;'''
assert s.count(o) == 1
s = s.replace(o, '''    for (auto& f : files) {
        std::string path = tmpDir + "/" + f.name;
        // ZB10S scpd: полный файл из resources/dlna, если он есть
        const QString full = QFileInfo(QString::fromStdString(m_templatePath)).absolutePath()
                             + "/" + QString::fromLatin1(f.name);
        if (QFile::exists(full)) {
            QFile::remove(QString::fromStdString(path));
            if (QFile::copy(full, QString::fromStdString(path))) continue;
        }
        std::ofstream out(path);
        if (out.is_open()) {
            out << f.content;''')
if "#include <QFileInfo>" not in s:
    s = s.replace("#include <QDir>", "#include <QDir>\n#include <QFile>\n#include <QFileInfo>", 1)
assert "#include <QFileInfo>" in s
open(p, "w").write(s); print("ok")
