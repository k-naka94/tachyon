#include "link.h"
#include "sound.h"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QFileInfo>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickImageProvider>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSurfaceFormat>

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
        if (!bus.registerService(service)) {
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
