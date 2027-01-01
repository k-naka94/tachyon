#include "link.h"
#include "lan_drop.h"

#include <QClipboard>
#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusReply>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLibrary>
#include <QMimeData>
#include <QMimeDatabase>
#include <QRegion>
#include <QStandardPaths>

Link::Link(QObject *parent) : QObject(parent) {}

Link::~Link() { lan_drop_stop(m_core); }

void Link::start() {
    const auto env = [](const char *name, const QString &otherwise) {
        const QString value = qEnvironmentVariable(name);
        return value.isEmpty() ? otherwise : value;
    };
    const QString config = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation);
    QJsonObject o{
        {"settings", env("LAN_DROP_SETTINGS", config + "/lan-drop")},
        {"folder", env("LAN_DROP_FOLDER", QStandardPaths::writableLocation(QStandardPaths::DownloadLocation))},
    };
    if (qEnvironmentVariableIsSet("LAN_DROP_NAME")) o["name"] = qEnvironmentVariable("LAN_DROP_NAME");
    if (qEnvironmentVariableIsSet("LAN_DROP_PORT")) o["port"] = qEnvironmentVariableIntValue("LAN_DROP_PORT");
    if (qEnvironmentVariableIsSet("LAN_DROP_WAIT")) o["wait"] = qEnvironmentVariableIntValue("LAN_DROP_WAIT");
    m_core = lan_drop_start(QJsonDocument(o).toJson(QJsonDocument::Compact).constData(), &Link::heard, this);
}

// Runs on one of the core's threads, so it only hands the event to the window's thread.
void Link::heard(void *context, const char *event) {
    auto *self = static_cast<Link *>(context);
    const QVariantMap map = QJsonDocument::fromJson(QByteArray(event)).object().toVariantMap();
    QMetaObject::invokeMethod(self, [self, map] { emit self->event(map); }, Qt::QueuedConnection);
}

void Link::run(const QVariantMap &command) {
    if (!m_core) return;
    const auto json = QJsonDocument(QJsonObject::fromVariantMap(command)).toJson(QJsonDocument::Compact);
    if (!lan_drop_do(m_core, json.constData())) qWarning("The core did not understand a command");
}

QVariantList Link::look(const QList<QUrl> &urls) const {
    QStringList paths;
    for (const QUrl &url : urls)
        if (url.isLocalFile()) paths << url.toLocalFile();
    return lookAt(paths);
}

QVariantList Link::lookAt(const QStringList &paths) const {
    static const QMimeDatabase types;
    QVariantList out;
    for (const QString &path : paths) {
        const QFileInfo info(path);
        if (!info.exists()) continue;
        const QString full = QDir::cleanPath(info.absoluteFilePath());
        const QString ending = info.suffix().left(5).toUpper();
        QString group = ending.isEmpty() ? QStringLiteral("other") : ending;
        QString ext = ending.isEmpty() ? QStringLiteral("File") : ending;
        QUrl thumb;
        if (info.isDir()) {
            group = QStringLiteral("folder");
            ext = QStringLiteral("Folder");
        } else {
            const QString type = types.mimeTypeForFile(info, QMimeDatabase::MatchExtension).name();
            if (type.startsWith("image/")) {
                group = QStringLiteral("photo");
                // Huge pictures are drawn as plain cards, so they can't stall the window.
                if (info.size() < 200 * 1000 * 1000) thumb = QUrl::fromLocalFile(full);
            } else if (type.startsWith("video/")) {
                group = QStringLiteral("video");
            }
        }
        out << QVariantMap{{"path", full}, {"name", QFileInfo(full).fileName()}, {"group", group},
                           {"ext", ext}, {"thumb", thumb}, {"text", QString()}};
    }
    return out;
}

QString Link::fresh(const QString &name) {
    const QFileInfo info(name);
    for (int n = 1;; ++n) {
        const QString path = m_pasted.filePath(
            n == 1 ? name : QStringLiteral("%1 %2.%3").arg(info.completeBaseName()).arg(n).arg(info.suffix()));
        if (!QFile::exists(path)) return path;
    }
}

QVariantList Link::note(const QString &text) {
    if (text.trimmed().isEmpty() || !m_pasted.isValid()) return {};
    const QString path = fresh(QStringLiteral("Note.txt"));
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(text.toUtf8()) < 0) return {};
    file.close();
    QVariantMap item = lookAt({path}).value(0).toMap();
    item["group"] = QStringLiteral("text");
    item["text"] = text.trimmed().left(240);
    return {item};
}

QVariantList Link::paste() {
    const QMimeData *data = QGuiApplication::clipboard()->mimeData();
    if (!data) return {};
    if (data->hasUrls()) {
        const QVariantList files = look(data->urls());
        if (!files.isEmpty()) return files;
    }
    if (data->hasImage() && m_pasted.isValid()) {
        const QImage image = qvariant_cast<QImage>(data->imageData());
        const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyy-MM-dd HH.mm.ss"));
        const QString path = fresh(QStringLiteral("Pasted %1.png").arg(stamp));
        if (!image.isNull() && image.save(path)) return lookAt({path});
    }
    return data->hasText() ? note(data->text()) : QVariantList();
}

void Link::show(const QStringList &paths) const {
    QStringList urls;
    for (const QString &path : paths.mid(0, 50)) urls << QUrl::fromLocalFile(path).toString(QUrl::FullyEncoded);
    if (urls.isEmpty()) return;
    QDBusInterface files("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1");
    if (files.isValid() && files.call("ShowItems", urls, QString()).type() != QDBusMessage::ErrorMessage) return;
    QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(paths.first()).absolutePath()));
}

void Link::copy(const QString &text) const { QGuiApplication::clipboard()->setText(text); }

void Link::notify(const QString &title, const QString &text) {
    QDBusInterface desktop("org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications");
    if (!desktop.isValid()) return;
    const QVariantMap hints{{"desktop-entry", "lan-drop"}};
    // Names come from another device, so nothing in them may be read as markup.
    const QDBusReply<uint> id = desktop.call("Notify", QGuiApplication::applicationDisplayName(), m_notice, "lan-drop",
                                             title, text.toHtmlEscaped(), QStringList(), hints, -1);
    if (id.isValid()) m_notice = id.value();
}

bool Link::frost(QWindow *window) const {
    // KDE's own library does this on both Wayland and X11. It is found while running, so the app
    // also starts on desktops that don't have it.
    using Blur = void (*)(QWindow *, bool, const QRegion &);
    using Has = bool (*)(int);
    static QLibrary kde(QStringLiteral("KF6WindowSystem"), 6);
    static const auto blur = reinterpret_cast<Blur>(kde.resolve("_ZN14KWindowEffects16enableBlurBehindEP7QWindowbRK7QRegion"));
    static const auto has = reinterpret_cast<Has>(kde.resolve("_ZN14KWindowEffects17isEffectAvailableENS_6EffectE"));
    constexpr int BlurBehind = 7;
    if (!window || !blur || !has || !has(BlurBehind)) return false;
    blur(window, true, QRegion());
    return true;
}

void Link::open(const QStringList &paths) { emit opened(lookAt(paths)); }
