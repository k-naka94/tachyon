#pragma once
#include <QObject>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUrl>
#include <QVariant>
#include <QWindow>

struct Tachyon;

// Everything the window can't do by itself: the core, the clipboard, and the desktop.
class Link : public QObject {
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "io.github.k_naka94.Tachyon")
public:
    explicit Link(QObject *parent = nullptr);
    ~Link() override;
    void start();
    Q_PROPERTY(QString version READ version CONSTANT)
    static QString settings();

    Q_PROPERTY(bool busy MEMBER m_busy)
    Q_INVOKABLE void run(const QVariantMap &command);
    /// What to show for each file or folder. Anything that isn't a local file is left out.
    Q_INVOKABLE QVariantList look(const QList<QUrl> &urls) const;
    Q_INVOKABLE QVariantList lookAt(const QStringList &paths) const;
    /// More about one file or folder, for the big preview.
    Q_INVOKABLE QVariantMap details(const QString &path) const;
    /// The folder a file is in. Empty for pasted things, which have no folder worth showing.
    Q_INVOKABLE QUrl folderOf(const QString &path) const;
    /// What is in a folder, folders first. Files come along so a full folder doesn't look empty.
    Q_INVOKABLE QVariantMap inside(const QString &path) const;
    Q_INVOKABLE QString downloads() const { return QStandardPaths::writableLocation(QStandardPaths::DownloadLocation); }
    /// Where people usually keep things.
    Q_INVOKABLE QVariantList places() const;
    Q_INVOKABLE QVariantList paste();
    Q_INVOKABLE QVariantList note(const QString &text);
    /// Opens the file manager with these files selected. Never opens the files themselves.
    Q_INVOKABLE void show(const QStringList &paths) const;
    Q_INVOKABLE void copy(const QString &text) const;
    Q_INVOKABLE void notify(const QString &title, const QString &text);
    /// Asks the desktop to blur what is behind the window. False if it can't.
    Q_INVOKABLE bool frost(QWindow *window) const;

public slots:
    /// Called over D-Bus when the app is opened a second time.
    Q_SCRIPTABLE void open(const QStringList &paths);
    /// Which version this is, so that a newer one can take over.
    Q_SCRIPTABLE QString version() const;
    /// Closes this window for a newer version. False in the middle of a transfer.
    Q_SCRIPTABLE bool leave();

signals:
    void event(const QVariantMap &event);
    void opened(const QVariantList &items);

private:
    static void heard(void *context, const char *event);
    QString fresh(const QString &name);
    bool m_busy = false;
    Tachyon *m_core = nullptr;
    QTemporaryDir m_pasted;
    uint m_notice = 0;
};
