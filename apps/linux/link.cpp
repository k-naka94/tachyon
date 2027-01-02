#include "link.h"
#include "tachyon.h"

#include <QStorageInfo>
#include <QClipboard>
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusReply>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QIcon>
#include <QImage>
#include <QImageReader>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLibrary>
#include <QLocale>
#include <QMimeData>
#include <QMimeDatabase>
#include <QRegion>
#include <QStandardPaths>

Link::Link(QObject *parent) : QObject(parent) {}

Link::~Link() { tachyon_stop(m_core); }

QString Link::settings() {
    const QString asked = qEnvironmentVariable("TACHYON_SETTINGS");
    return asked.isEmpty() ? QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation) + "/tachyon" : asked;
}

void Link::start() {
    const auto env = [](const char *name, const QString &otherwise) {
        const QString value = qEnvironmentVariable(name);
        return value.isEmpty() ? otherwise : value;
    };
    QJsonObject o{
        {"settings", settings()},
        {"folder", env("TACHYON_FOLDER", QStandardPaths::writableLocation(QStandardPaths::DownloadLocation))},
    };
    o["phones"] = true;
    if (qEnvironmentVariableIsSet("TACHYON_SITE")) o["site"] = qEnvironmentVariable("TACHYON_SITE"); // For tests.
    if (qEnvironmentVariableIsSet("TACHYON_NAME")) o["name"] = qEnvironmentVariable("TACHYON_NAME");
    if (qEnvironmentVariableIsSet("TACHYON_PORT")) o["port"] = qEnvironmentVariableIntValue("TACHYON_PORT");
    if (qEnvironmentVariableIsSet("TACHYON_WAIT")) o["wait"] = qEnvironmentVariableIntValue("TACHYON_WAIT");
    m_core = tachyon_start(QJsonDocument(o).toJson(QJsonDocument::Compact).constData(), &Link::heard, this);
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
    if (!tachyon_do(m_core, json.constData())) qWarning("The core did not understand a command");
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

// A thumbnail the file manager already made, which is how videos and PDFs get a picture.
static QUrl ready_made(const QFileInfo &info) {
    const QByteArray url = QUrl::fromLocalFile(info.absoluteFilePath()).toEncoded(QUrl::FullyEncoded);
    const QString name = QString::fromLatin1(QCryptographicHash::hash(url, QCryptographicHash::Md5).toHex()) + ".png";
    const QDir cache(QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation) + "/thumbnails");
    for (const char *size : {"xx-large", "x-large", "large"}) {
        const QFileInfo made(cache.filePath(QLatin1String(size) + '/' + name));
        if (made.exists() && made.lastModified() >= info.lastModified()) return QUrl::fromLocalFile(made.filePath());
    }
    return {};
}

QVariantMap Link::details(const QString &path) const {
    static const QMimeDatabase types;
    const QFileInfo info(path);
    if (!info.exists()) return {{"line", "This file isn't there any more."}};
    const QMimeType type = types.mimeTypeForFile(info);
    const QLocale locale;
    QStringList line;
    QVariantMap out;
    if (info.isDir()) {
        const auto inside = QDir(path).entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).size();
        line << "Folder" << (inside == 1 ? QStringLiteral("1 item") : QStringLiteral("%1 items").arg(inside));
        if (QIcon::hasThemeIcon("folder")) out["icon"] = "folder";
    } else {
        line << type.comment() << locale.formattedDataSize(info.size(), 1, QLocale::DataSizeSIFormat);
        for (const QString &name : {type.iconName(), type.genericIconName()})
            if (!out.contains("icon") && QIcon::hasThemeIcon(name)) out["icon"] = name;
        if (type.name().startsWith("image/")) {
            QImageReader reader(path);
            QSize size = reader.size();
            if (reader.transformation() & QImageIOHandler::TransformationRotate90) size.transpose();
            if (size.isValid()) {
                line.insert(1, QStringLiteral("%1 × %2").arg(size.width()).arg(size.height()));
                out["size"] = size;
            }
        } else if (type.inherits("text/plain")) {
            QFile file(path);
            if (file.open(QIODevice::ReadOnly)) {
                const QByteArray start = file.read(20000);
                if (!start.contains('\0')) out["text"] = QString::fromUtf8(start) + (file.atEnd() ? "" : "\n…");
            }
        } else if (const QUrl picture = ready_made(info); !picture.isEmpty()) {
            out["thumb"] = picture;
            out["size"] = QImageReader(picture.toLocalFile()).size();
        }
    }
    line << locale.toString(info.lastModified(), QLocale::ShortFormat);
    out["line"] = line.join("  ·  ");
    QString place = info.absolutePath();
    if (place.startsWith(m_pasted.path())) place = "Pasted";
    else if (place == QDir::homePath() || place.startsWith(QDir::homePath() + '/')) place.replace(0, QDir::homePath().size(), "~");
    out["place"] = place;
    return out;
}

QUrl Link::folderOf(const QString &path) const {
    const QString place = QFileInfo(path).absolutePath();
    return place.startsWith(m_pasted.path()) ? QUrl() : QUrl::fromLocalFile(place);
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

QVariantMap Link::inside(const QString &path) const {
    const QFileInfo info(path);
    if (!info.isDir()) return {};
    const QString at = QDir::cleanPath(info.absoluteFilePath());
    QDir dir(at);
    QVariantList items;
    const auto add = [&](QDir::Filters what, bool folder, int most) {
        for (const QString &name : dir.entryList(what | QDir::NoDotAndDotDot, QDir::Name | QDir::IgnoreCase | QDir::LocaleAware)) {
            if (most-- <= 0) break;
            items << QVariantMap{{QStringLiteral("name"), name}, {QStringLiteral("path"), dir.filePath(name)}, {QStringLiteral("folder"), folder}};
        }
    };
    add(QDir::Dirs, true, 5000);
    add(QDir::Files, false, 1000);
    const QString name = dir.isRoot() ? at : dir.dirName();
    return {{QStringLiteral("path"), at}, {QStringLiteral("name"), at == QDir::homePath() ? QStringLiteral("Home") : name},
            {QStringLiteral("up"), dir.isRoot() ? QString() : QDir::cleanPath(at + QStringLiteral("/.."))},
            {QStringLiteral("closed"), !info.isReadable() || !info.isExecutable()}, {QStringLiteral("items"), items}};
}

QVariantList Link::places() const {
    QVariantList out{QVariantMap{{QStringLiteral("name"), QStringLiteral("Home")}, {QStringLiteral("path"), QDir::homePath()}}};
    const auto add = [&](const QString &name, const QString &path) {
        for (const QVariant &one : out) if (one.toMap().value(QStringLiteral("path")) == path) return;
        if (QFileInfo(path).isDir()) out << QVariantMap{{QStringLiteral("name"), name}, {QStringLiteral("path"), path}};
    };
    for (const auto kind : {QStandardPaths::DesktopLocation, QStandardPaths::DownloadLocation, QStandardPaths::DocumentsLocation, QStandardPaths::PicturesLocation, QStandardPaths::MoviesLocation, QStandardPaths::MusicLocation})
        add(QDir(QStandardPaths::writableLocation(kind)).dirName(), QDir::cleanPath(QStandardPaths::writableLocation(kind)));
    // Other drives, such as a memory card or a second disk.
    for (const QStorageInfo &drive : QStorageInfo::mountedVolumes()) {
        const QString at = drive.rootPath();
        if (out.size() < 11 && drive.isReady() && (at.startsWith(QLatin1String("/run/media/")) || at.startsWith(QLatin1String("/media/")) || at.startsWith(QLatin1String("/mnt/")))) add(drive.displayName() == at ? QDir(at).dirName() : drive.displayName(), at);
    }
    return out;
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
    const QVariantMap hints{{"desktop-entry", "tachyon"}};
    // Names come from another device, so nothing in them may be read as markup.
    const QDBusReply<uint> id = desktop.call("Notify", QGuiApplication::applicationDisplayName(), m_notice, "tachyon",
                                             title, text.toHtmlEscaped(), QStringList(), hints, -1);
    if (id.isValid()) m_notice = id.value();
}

bool Link::frost(QWindow *window) const {
    // KDE's own library does this on both Wayland and X11. It is found while running, so the app
    // also starts on desktops that don't have it.
    using Blur = void (*)(QWindow *, bool, const QRegion &);
    using Has = bool (*)(int);
    // With the Qt packed in the AppImage, the system's KDE library would mix two copies of Qt.
    if (qEnvironmentVariableIsSet("TACHYON_OWN_QT")) return false;
    static QLibrary kde(QStringLiteral("KF6WindowSystem"), 6);
    static const auto blur = reinterpret_cast<Blur>(kde.resolve("_ZN14KWindowEffects16enableBlurBehindEP7QWindowbRK7QRegion"));
    static const auto has = reinterpret_cast<Has>(kde.resolve("_ZN14KWindowEffects17isEffectAvailableENS_6EffectE"));
    constexpr int BlurBehind = 7;
    if (!window || !blur || !has || !has(BlurBehind)) return false;
    blur(window, true, QRegion());
    return true;
}

void Link::open(const QStringList &paths) { emit opened(lookAt(paths)); }

QString Link::version() const { return QStringLiteral(TACHYON_VERSION); }

bool Link::leave() {
    if (m_busy) return false;
    // After this answer has been sent.
    QMetaObject::invokeMethod(qApp, &QCoreApplication::quit, Qt::QueuedConnection);
    return true;
}
