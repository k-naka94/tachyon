#include "link.h"

#include <QApplication>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QFileInfo>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QSurfaceFormat>

int main(int argc, char *argv[]) {
    // The window has to have an alpha channel for the desktop to show through.
    QSurfaceFormat format = QSurfaceFormat::defaultFormat();
    format.setAlphaBufferSize(8);
    QSurfaceFormat::setDefaultFormat(format);
    QQuickWindow::setDefaultAlphaBuffer(true);

    QApplication app(argc, argv);
    app.setApplicationName("lan-drop");
    app.setApplicationDisplayName("Lan Drop");
    app.setDesktopFileName("lan-drop");
    app.setWindowIcon(QIcon::fromTheme("lan-drop", QIcon(":/icon.svg")));
    QQuickStyle::setStyle("Basic");

    QStringList files;
    for (const QString &arg : app.arguments().mid(1)) {
        const QUrl url(arg);
        files << QFileInfo(url.isLocalFile() ? url.toLocalFile() : arg).absoluteFilePath();
    }

    // Opening the app again brings up the window that is already there.
    const QString service = qEnvironmentVariable("LAN_DROP_SERVICE", "io.github.k_naka94.LanDrop");
    auto bus = QDBusConnection::sessionBus();
    Link link;
    if (bus.isConnected()) {
        if (!bus.registerService(service)) {
            QDBusInterface(service, "/app", "io.github.k_naka94.LanDrop").call("open", files);
            return 0;
        }
        bus.registerObject("/app", &link, QDBusConnection::ExportScriptableSlots);
    }

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty("link", &link);
    engine.load(QUrl("qrc:/qml/Main.qml"));
    if (engine.rootObjects().isEmpty()) return 1;
    link.start();
    if (!files.isEmpty()) link.open(files);
    return app.exec();
}
