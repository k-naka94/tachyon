#include "link.h"
#include "sound.h"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QDBusReply>
#include <QFileInfo>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSurfaceFormat>
#include <QThread>
#include <QVersionNumber>

#include <csignal>

// The desktop's own icon for a type of file.
class FileIcons : public QQuickImageProvider {
public:
    FileIcons() : QQuickImageProvider(QQuickImageProvider::Pixmap) {}
    QPixmap requestPixmap(const QString &id, QSize *size, const QSize &wanted) override {
        const QPixmap icon = QIcon::fromTheme(id, QIcon::fromTheme("unknown")).pixmap(wanted.isValid() ? wanted : QSize(168, 168));
        if (size) *size = icon.size();
        return icon;
    }
};

// Takes the place of an older Tachyon that is still open, so opening a new version always shows the
// new version. False if the one that is open should stay.
static bool replace(QDBusConnection &bus, const QString &service) {
    QDBusInterface other(service, "/app", "io.github.k_naka94.Tachyon");
    const QDBusReply<QString> theirs = other.call("version");
    if (theirs.isValid() && QVersionNumber::fromString(theirs.value()) >= QVersionNumber::fromString(TACHYON_VERSION)) return false;
    if (theirs.isValid()) {
        const QDBusReply<bool> left = other.call("leave");
        if (!left.isValid() || !left.value()) return false;
    } else {
        // Version 1.0 can't be asked, so it is closed the way the system would.
        const QDBusReply<uint> pid = bus.interface()->servicePid(service);
        if (!pid.isValid() || pid.value() <= 1 || ::kill(pid_t(pid.value()), SIGTERM) != 0) return false;
    }
    for (int i = 0; i < 50; ++i) {
        if (bus.registerService(service)) return true;
        QThread::msleep(100);
    }
    return false;
}

int main(int argc, char *argv[]) {
    // The window has to have an alpha channel for the desktop to show through.
    QSurfaceFormat format = QSurfaceFormat::defaultFormat();
    format.setAlphaBufferSize(8);
    QSurfaceFormat::setDefaultFormat(format);
    QQuickWindow::setDefaultAlphaBuffer(true);

    QApplication app(argc, argv);
    app.setApplicationName("tachyon");
    app.setApplicationDisplayName("Tachyon");
    app.setDesktopFileName("tachyon");
    app.setWindowIcon(QIcon::fromTheme("tachyon", QIcon(":/icon.png")));
    QQuickStyle::setStyle("Basic");

    QStringList files;
    for (const QString &arg : app.arguments().mid(1)) {
        const QUrl url(arg);
        files << QFileInfo(url.isLocalFile() ? url.toLocalFile() : arg).absoluteFilePath();
    }

    // Opening the app again brings up the window that is already there.
    const QString service = qEnvironmentVariable("TACHYON_SERVICE", "io.github.k_naka94.Tachyon");
    auto bus = QDBusConnection::sessionBus();
    Link link;
    if (bus.isConnected()) {
        if (!bus.registerService(service) && !replace(bus, service)) {
            QDBusInterface(service, "/app", "io.github.k_naka94.Tachyon").call("open", files);
            return 0;
        }
        bus.registerObject("/app", &link, QDBusConnection::ExportScriptableSlots);
    }

    Sound sound(Link::settings());
    QQmlApplicationEngine engine;
    engine.addImageProvider("files", new FileIcons);
    engine.rootContext()->setContextProperty("link", &link);
    engine.rootContext()->setContextProperty("sound", &sound);
    engine.load(QUrl("qrc:/qml/Main.qml"));
    if (engine.rootObjects().isEmpty()) return 1;
    // What the AppImage sets for itself must not reach the file manager when it opens a folder.
    if (qEnvironmentVariableIsSet("TACHYON_OWN_QT")) {
        const QByteArray before = qgetenv("TACHYON_LIBRARIES");
        before.isEmpty() ? qunsetenv("LD_LIBRARY_PATH") : qputenv("LD_LIBRARY_PATH", before);
        for (const char *name : {"QT_PLUGIN_PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "TACHYON_LIBRARIES"}) qunsetenv(name);
    }
    link.start();
    if (!files.isEmpty()) link.open(files);
    return app.exec();
}
